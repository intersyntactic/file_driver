import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:checked_json/checked_json.dart';
import 'package:is_content_id/is_content_id.dart';
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_format/is_logbook_format.dart' show Kind;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart';
import 'package:is_shapes/is_shapes.dart';

import 'files_under_root.dart';
import 'logbook_entries.dart';

/// Writes one logbook entry of [kind] after [previous], or starting a chain
/// of its own when [previous] is null.
typedef WritesEntry = Future<WriteResult> Function(
  Kind kind,
  List<int> body, {
  ObjectId? previous,
});

/// Every entry of [kinds] after [from], then each new one as it is added.
typedef SubscribesToEntries = Stream<Subscribed> Function({
  Set<Kind>? kinds,
  ObjectId? from,
});

/// The encoded outcome of [grant], a grant's body, carried out by [files].
typedef AnswersGrant = Future<Object?> Function(
  FilesUnderRoot files,
  JsonObject grant,
);

/// The driver could not go on, so it stops; its unit's `ExecStopPost=` then
/// records `stopped`, and the airlock answers what it left.
final class DriverStopped implements Exception {
  const DriverStopped(this.why);

  final String why;

  @override
  String toString() => 'the file driver stopped: $why';
}

/// One suit's file driver for one run: it takes that suit's file grants from
/// the logbook, one at a time, carries each out, and records its outcome.
///
/// It writes `file-driver-serving`, then reads `file-request-granted` from
/// that entry on, so it never sees a grant from before its run: the airlock
/// has answered those. For each grant naming its suit it writes
/// `file-request-taken` extending the grant, carries the request out, and
/// writes the outcome extending its `taken`. The logbook's tip check makes a
/// grant answered once: a `taken` refused as not the tip means the airlock
/// answered first, and the grant is left alone.
final class FileDriver {
  /// [elapsed] is the time since some fixed moment, from a clock that only
  /// moves forward: a [Stopwatch] started now, by default. The wall clock
  /// can be stepped, which would stop a healthy grant or hide a hung one.
  /// [answerGrant] carries a grant out: on an isolate of its own by
  /// default, so a slow disk call can't hold up the watchdog's ping.
  FileDriver({
    required this.suit,
    required this.run,
    required this.files,
    required this._writeEntry,
    required this._subscribe,
    Duration Function()? elapsed,
    this._answerGrant = answerOnAnotherIsolate,
  }) : _elapsed = elapsed ?? _stopwatchFromNow();

  static Duration Function() _stopwatchFromNow() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  final Suit suit;
  final Run run;
  final FilesUnderRoot files;

  final WritesEntry _writeEntry;
  final SubscribesToEntries _subscribe;
  final Duration Function() _elapsed;
  final AnswersGrant _answerGrant;

  Duration? _grantStartedAt;

  /// Whether the driver is making progress: waiting for a grant, or on one
  /// that began less than [limit] ago, from writing its `taken` to writing
  /// its outcome; and, from the start of [serve] until the subscription
  /// delivers anything, not starting for longer than [limit]. The watchdog pings
  /// only while this holds, so a driver stuck anywhere, on the disk or on
  /// the logbook, lets systemd stop it.
  bool isAlive(Duration limit) => [
    _startingSince,
    _grantStartedAt,
  ].every((since) => since == null || _elapsed() - since < limit);

  Duration? _startingSince;

  /// Serves until the subscription fails or ends, which throws, as does a
  /// write the driver can't be sure of: it stops rather than guess.
  Future<Never> serve() async {
    _startingSince = _elapsed();
    final from = switch (await _writeEntry(
      fileDriverServingKind,
      entryBody(FileDriverServing(suit: suit, run: run).toJson()),
    )) {
      Written(:final entry) || AlreadyRecorded(:final entry) => entry,
      final other &&
          (NotTip() || WriteRefused() || WriteFailed() || Unanswered()) =>
        throw DriverStopped('serving not recorded: $other'),
    };
    await for (final entry in _subscribe(
      kinds: kindsTheFileDriverSubscribesTo,
      from: from,
    )) {
      // Anything delivered shows the subscription is live, so starting is
      // over; a backlog of grants is then timed grant by grant.
      _startingSince = null;
      if (entry is Entry) await _consider(entry);
    }
    throw const DriverStopped('the logbook ended the subscription');
  }

  Future<void> _consider(Entry entry) async {
    final json = jsonObjectOfBody(entry.body);
    final address = json == null ? null : FileRequestGranted.addressIn(json);
    if (json == null || address == null) {
      stderr.writeln(
        'is_file_driver: ${entry.id.hex} names no suit and proposal it can read',
      );
      return;
    }
    if (address.suit != suit) return;
    _grantStartedAt = _elapsed();
    try {
      await _take(entry.id, address.proposed, json);
    } finally {
      _grantStartedAt = null;
    }
  }

  Future<void> _take(ObjectId grant, EntryId proposed, JsonObject json) async {
    final taken = switch (await _writeEntry(
      fileRequestTakenKind,
      entryBody(FileRequestTaken(proposed).toJson()),
      previous: grant,
    )) {
      Written(:final entry) => entry,
      NotTip() || AlreadyRecorded() => null,
      final other && (WriteRefused() || WriteFailed() || Unanswered()) =>
        throw DriverStopped('taking ${grant.hex} not recorded: $other'),
    };
    if (taken == null) {
      stderr.writeln('is_file_driver: ${proposed.hex} already answered');
      return;
    }
    final result = await _answerGrant(files, json);
    switch (await _writeEntry(
      outcomeOfProposedActionKind,
      outcomeBody(proposed, result),
      previous: taken,
    )) {
      case Written() || AlreadyRecorded():
        return;
      // The airlock answers a taken grant only when it holds this run
      // ended, so another run of this suit is serving: stop.
      case final other && NotTip():
        throw DriverStopped(
          '${proposed.hex} was answered for a stopped run after this run '
          'carried it out: $other',
        );
      case final other && (WriteRefused() || WriteFailed() || Unanswered()):
        throw DriverStopped(
          'the outcome of ${proposed.hex} not recorded: $other',
        );
    }
  }
}

/// The encoded outcome of [grant], a grant's body: its request carried out
/// by [files], or [NothingRan] naming the field when it isn't a grant this
/// driver knows (a key it doesn't read, a request it can't decode). This is
/// what the outcome entry's `result` holds.
Future<Object?> outcomeOfGrant(FilesUnderRoot files, JsonObject grant) async {
  final FileRequestGranted decoded;
  try {
    decoded = FileRequestGranted.fromJson(grant);
  } on FormatException catch (e) {
    return encodeOutcome<Never>(
      NothingRan('not a grant: ${e.message}'),
      (output) => output,
    );
  }
  return files.answer(decoded.request);
}

/// [outcomeOfGrant] worked out on an isolate of its own. Every read and
/// write is a kernel call that holds its isolate until it returns, so here
/// a slow one holds only that isolate, and the driver's timers, the
/// watchdog's ping among them, keep running.
Future<Object?> answerOnAnotherIsolate(
  FilesUnderRoot files,
  JsonObject grant,
) => Isolate.run(() => outcomeOfGrant(files, grant));
