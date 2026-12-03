import 'dart:async';
import 'dart:io';

import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';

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
  /// [now] is the time, the system clock's by default.
  FileDriver({
    required this.suit,
    required this.run,
    required this.files,
    required this._writeEntry,
    required this._subscribe,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Suit suit;
  final Run run;
  final FilesUnderRoot files;

  final WritesEntry _writeEntry;
  final SubscribesToEntries _subscribe;
  final DateTime Function() _now;

  DateTime? _carryingOutSince;

  /// Whether the driver is making progress: waiting for a grant, or carrying
  /// one out that began less than [limit] ago. The watchdog pings only while
  /// this holds, so a grant that hangs lets systemd stop the driver.
  bool isAlive(Duration limit) => switch (_carryingOutSince) {
    null => true,
    final since => _now().difference(since) < limit,
  };

  /// Serves until the subscription fails or ends, which throws, as does a
  /// write the driver can't be sure of: it stops rather than guess.
  Future<Never> serve() async {
    final from = switch (await _writeEntry(
      fileDriverServingKind,
      servingBody(suit, run),
    )) {
      Written(:final entry) || AlreadyRecorded(:final entry) => entry,
      final other &&
          (NotTip() || WriteRefused() || WriteFailed() || Unanswered()) =>
        throw DriverStopped('serving not recorded: $other'),
    };
    await for (final entry in _subscribe(
      kinds: {fileRequestGrantedKind},
      from: from,
    )) {
      if (entry is Entry) await _consider(entry);
    }
    throw const DriverStopped('the logbook ended the subscription');
  }

  Future<void> _consider(Entry entry) async {
    final address = readGrantAddress(entry.body);
    if (address == null) {
      stderr.writeln(
        'is_file_driver: ${entry.id.hex} names no suit and proposal it can read',
      );
      return;
    }
    if (address.suit != suit) return;
    final taken = switch (await _writeEntry(
      fileRequestTakenKind,
      takenBody(address.proposed),
      previous: entry.id,
    )) {
      Written(:final entry) => entry,
      NotTip() || AlreadyRecorded() => null,
      final other && (WriteRefused() || WriteFailed() || Unanswered()) =>
        throw DriverStopped('taking ${entry.id.hex} not recorded: $other'),
    };
    if (taken == null) return;
    _carryingOutSince = _now();
    final Object? result;
    try {
      result = await _carryOut(entry.body);
    } finally {
      _carryingOutSince = null;
    }
    switch (await _writeEntry(
      outcomeOfProposedActionKind,
      outcomeBody(address.proposed, result),
      previous: taken,
    )) {
      case Written() || AlreadyRecorded():
        return;
      case NotTip():
        stderr.writeln(
          'is_file_driver: ${address.proposed.hex} was answered first by the '
          'airlock; this run carried it out anyway',
        );
      case final other && (WriteRefused() || WriteFailed() || Unanswered()):
        throw DriverStopped(
          'the outcome of ${address.proposed.hex} not recorded: $other',
        );
    }
  }

  /// The encoded outcome of the grant in [body]: its request carried out,
  /// or [NothingRan] naming the field when the grant doesn't decode.
  Future<Object?> _carryOut(List<int> body) async {
    try {
      return await files.answer(readGrant(body).request);
    } on FormatException catch (e) {
      return encodeOutcome<Never>(
        NothingRan('not a grant: ${e.message}'),
        (output) => output,
      );
    }
  }
}
