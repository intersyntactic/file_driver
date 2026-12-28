import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart';
import 'package:is_driver_vocabulary/is_driver_vocabulary.dart' show FileDriver;
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart'
    show FileText;
import 'package:is_flight_director_entries/is_flight_director_entries.dart'
    show
        AllowedRead,
        AllowedReadBytes,
        AllowedWrite,
        FlightDirectorDecisionOnAction,
        ForThisDriver,
        NotForThisDriver;
import 'package:is_logbook_client/is_logbook_client.dart'
    show Entry, Subscribed;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show DriverName, Kind, TakeBody, TakeNonce, UserId;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show FileDriverUser, NumberedSuit, OneUser, Suit;
import 'package:checked_json/checked_json.dart' show JsonValue;

import 'files_under_root.dart';

/// A file action the flight director allowed one suit's file driver, as its
/// decision entry holds it: what runs, and the proposal its outcome answers.
sealed class AllowedFileAction {
  const AllowedFileAction._(this.proposed);

  /// The proposal the decision answers, which the outcome names.
  final EntryId proposed;

  /// [entry] read as a file action allowed to [driver]; null when it is not
  /// a decision, or is a deny or an allow to another driver. A decision
  /// that can't be read throws a [FormatException], which the take loop
  /// reports and skips.
  static AllowedFileAction? read(Entry entry, FileDriver driver) {
    if (entry.kind != Kind.flightDirectorDecisionOnAction) return null;
    return switch (FlightDirectorDecisionOnAction.readForDriver(
      entry.body,
      driver,
    )) {
      NotForThisDriver() => null,
      ForThisDriver(
        entry: FlightDirectorDecisionOnAction(:final proposed),
        allow: AllowedRead(:final path),
      ) =>
        AllowedFileRead._(proposed, path),
      ForThisDriver(
        entry: FlightDirectorDecisionOnAction(:final proposed),
        allow: AllowedReadBytes(:final path),
      ) =>
        AllowedFileReadBytes._(proposed, path),
      ForThisDriver(
        entry: FlightDirectorDecisionOnAction(:final proposed),
        allow: AllowedWrite(:final file),
      ) =>
        AllowedFileWrite._(proposed, file),
      // Only the three file allows name a file driver.
      ForThisDriver(:final allow) => throw FormatException(
        'an allow to ${driver.name} that is not a file action: '
        '${allow.runtimeType}',
      ),
    };
  }
}

/// A read of [path] as text.
final class AllowedFileRead extends AllowedFileAction {
  const AllowedFileRead._(super.proposed, this.path) : super._();

  final RelativePath path;
}

/// A read of [path]'s exact bytes.
final class AllowedFileReadBytes extends AllowedFileAction {
  const AllowedFileReadBytes._(super.proposed, this.path) : super._();

  final RelativePath path;
}

/// A write of [file].
final class AllowedFileWrite extends AllowedFileAction {
  const AllowedFileWrite._(super.proposed, this.file) : super._();

  final FileText file;
}

/// The decision, take, serving and outcome entries of one file driver
/// process: [run] of a unit of [driver], running as [user]. It reads only
/// allows to [driver], so a unit takes only its own suit's file actions.
///
/// An outcome's output is carried as the JSON its allow's codec writes
/// ([carryOutAllowed]), so one entry type serves all three actions.
final class FileTakeEntries
    implements ReadsAndWritesTakeEntries<AllowedFileAction, JsonValue> {
  FileTakeEntries({
    required this.driver,
    required UnitRun run,
    required this.user,
  }) : _serving = OtherDriverProcessServing.of(
         driver.name,
         run,
       )!; // a file driver is no program driver

  final FileDriver driver;

  /// The user this process runs as, which every take names.
  final UserId user;

  final OtherDriverProcessServing _serving;

  @override
  EntryToWrite get serving =>
      (kind: Kind.driverProcessServing, body: _serving.toEntryBody());

  @override
  Set<Kind> get kinds => {
    Kind.flightDirectorDecisionOnAction,
    Kind.take,
    Kind.outcomeOfProposedAction,
  };

  @override
  AllowedFileAction? allowed(Entry entry) =>
      AllowedFileAction.read(entry, driver);

  /// A read changes nothing, so a later process finishes an earlier one's
  /// read by reading again; a write it can only record as "it may have
  /// run".
  @override
  bool onlyReads(AllowedFileAction action) => switch (action) {
    AllowedFileRead() || AllowedFileReadBytes() => true,
    AllowedFileWrite() => false,
  };

  @override
  EntryToWrite take(TakeNonce nonce) =>
      (kind: Kind.take, body: TakeBody(user, nonce).encode());

  @override
  ({bool byThisUnit, TakeNonce nonce})? readTake(Entry entry) {
    if (entry.kind != Kind.take) return null;
    final take = TakeBody.parse(entry.body);
    if (take == null) return null;
    return (byThisUnit: take.user == user, nonce: take.nonce);
  }

  @override
  EntryToWrite outcome(AllowedFileAction action, Outcome<JsonValue> outcome) =>
      (
        kind: Kind.outcomeOfProposedAction,
        body: utf8.encode(
          jsonEncode(
            outcomeOfProposedActionToJson(
              action.proposed,
              outcome.toJson((output) => output.toJson()),
            ),
          ),
        ),
      );
}

/// [action] carried out by [files], its output turned into the JSON its
/// allow's codec writes (`Allow.outcomeToJson` in
/// is_flight_director_entries), which the outcome entry holds.
Future<Outcome<JsonValue>> carryOutAllowed(
  FilesUnderRoot files,
  AllowedFileAction action,
) async => switch (action) {
  AllowedFileRead(:final path) => _outputAsJson(
    await files.read(path),
    (result) => result.toJson(),
  ),
  AllowedFileReadBytes(:final path) => _outputAsJson(
    await files.readBytes(path),
    (result) => result.toJson(),
  ),
  AllowedFileWrite(:final file) => _outputAsJson(
    await files.write(file),
    (wrote) => wrote.toJson(),
  ),
};

Outcome<JsonValue> _outputAsJson<O extends Object>(
  Outcome<O> outcome,
  JsonValue Function(O output) toJson,
) => switch (outcome) {
  Ran(:final output) => Ran(toJson(output)),
  final NothingRan nothing => nothing,
  StoppedPartway(:final why, :final done, :final whatWouldFixIt) =>
    StoppedPartway(
      why: why,
      done: done == null ? null : toJson(done),
      whatWouldFixIt: whatWouldFixIt,
    ),
};

/// [carryOutAllowed] worked out on an isolate of its own, so a slow kernel
/// call holds only that isolate, and the watchdog's ping keeps running.
Future<Outcome<JsonValue>> carryOutOnAnotherIsolate(
  FilesUnderRoot files,
  AllowedFileAction action,
) => Isolate.run(() => carryOutAllowed(files, action));

/// Carries out file actions one at a time, in the order the take loop hands
/// them over, and says whether the one in hand is making progress. The take
/// loop starts every take at once; two writes to one file at once could
/// interleave, so they wait their turn here.
final class OneFileActionAtATime {
  /// [elapsed] is the time since some fixed moment, from a clock that only
  /// moves forward: a [Stopwatch] started now, by default. [carryOut] runs
  /// one action: on an isolate of its own by default.
  OneFileActionAtATime(
    this.files, {
    Duration Function()? elapsed,
    this._carryOut = carryOutOnAnotherIsolate,
  }) : _elapsed = elapsed ?? _stopwatchFromNow();

  static Duration Function() _stopwatchFromNow() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  final FilesUnderRoot files;
  final Duration Function() _elapsed;
  final Future<Outcome<JsonValue>> Function(
    FilesUnderRoot files,
    AllowedFileAction action,
  )
  _carryOut;

  Future<void> _last = Future.value();
  Duration? _startedAt;
  var _stopped = false;

  /// [action] carried out once every action handed over before it is done;
  /// [NothingRan] when [stop] was called before its turn came.
  Future<Outcome<JsonValue>> perform(AllowedFileAction action) {
    final result = _last.then((_) => _runNow(action));
    _last = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  /// Starts nothing more: the action in hand finishes, and each one still
  /// waiting its turn is answered [NothingRan], which is true of it. Called
  /// as the process stops, so a queue of writes doesn't outlast the stop.
  void stop() => _stopped = true;

  Future<Outcome<JsonValue>> _runNow(AllowedFileAction action) async {
    if (_stopped) {
      return const NothingRan('the driver process stopped before it began');
    }
    _startedAt = _elapsed();
    try {
      return await _carryOut(files, action);
    } finally {
      _startedAt = null;
    }
  }

  /// Whether no action has been in hand for [limit] or longer. The watchdog
  /// pings only while this holds, so an action stuck on the disk lets
  /// systemd stop the driver.
  bool isAlive(Duration limit) {
    final since = _startedAt;
    return since == null || _elapsed() - since < limit;
  }
}

/// Times the take loop's logbook calls for the watchdog: each write until
/// the logbook answers it, and each subscription until it first delivers
/// (its backlog ends with `CaughtUp`, so a live logbook always delivers).
/// A logbook that takes a call and never answers then lets systemd stop the
/// driver.
final class LogbookCallsInHand {
  /// [elapsed] as [OneFileActionAtATime] takes it.
  LogbookCallsInHand({Duration Function()? elapsed})
    : _elapsed = elapsed ?? OneFileActionAtATime._stopwatchFromNow();

  final Duration Function() _elapsed;

  /// When each call in hand began.
  final _since = <Object, Duration>{};

  /// [write], timed until it answers.
  WritesEntry timing(WritesEntry write) => (kind, body, {previous}) async {
    final call = Object();
    _since[call] = _elapsed();
    try {
      return await write(kind, body, previous: previous);
    } finally {
      _since.remove(call);
    }
  };

  /// [subscribe], each subscription timed until it first delivers, fails,
  /// ends, or is cancelled, as `close` cancels it.
  SubscribesToEntries timingFirstDelivery(SubscribesToEntries subscribe) =>
      ({kinds, from}) {
        // After subscribe returns, so a subscribe that throws leaves no mark.
        final source = subscribe(kinds: kinds, from: from);
        final call = Object();
        _since[call] = _elapsed();
        void answered() => _since.remove(call);
        StreamSubscription<Subscribed>? inner;
        late final StreamController<Subscribed> out;
        out = StreamController<Subscribed>(
          onListen: () => inner = source.listen(
            (item) {
              answered();
              out.add(item);
            },
            onError: (Object error, StackTrace stackTrace) {
              answered();
              out.addError(error, stackTrace);
            },
            onDone: () {
              answered();
              out.close();
            },
          ),
          onPause: () => inner?.pause(),
          onResume: () => inner?.resume(),
          onCancel: () {
            answered();
            return inner?.cancel();
          },
        );
        return out.stream;
      };

  /// Whether no call has been in hand for [limit] or longer.
  bool isAlive(Duration limit) =>
      _since.values.every((since) => _elapsed() - since < limit);
}

/// The file driver [name] names, when it serves [suit]'s files; null when
/// [name] is no file driver's, or another suit's.
FileDriver? fileDriverServing(Suit suit, String name) =>
    switch (DriverName.parse(name)) {
      final driverName? => switch (FileDriver.named(driverName)) {
        final driver? when driver.suit == suit => driver,
        _ => null,
      },
      null => null,
    };

/// The name [suit]'s file driver has, for a message: a numbered suit's
/// whole name, and root's with its agency left open, since root has none.
String fileDriverNameFor(Suit suit) => switch (suit) {
  final NumberedSuit numbered => FileDriverUser.of(numbered).name,
  OneUser() => '<agency>-file-driver-root',
};
