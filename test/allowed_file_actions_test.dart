import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show Action, ReadAction, ReadBytesAction, WriteAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ActionProposedByAgentLoop, ProposalOfAction, ProposedForTheModelCall;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart';
import 'package:is_driver_vocabulary/is_driver_vocabulary.dart' show FileDriver;
import 'package:is_file_driver/is_file_driver.dart'
    show
        AllowedFileAction,
        AllowedFileRead,
        AllowedFileReadBytes,
        AllowedFileWrite,
        FileTakeEntries,
        FilesUnderRoot,
        LogbookCallsInHand,
        OneFileActionAtATime,
        carryOutAllowed;
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart'
    show FileText, ReadResult, ReadText, Wrote;
import 'package:is_flight_director_entries/is_flight_director_entries.dart'
    show
        Allow,
        AllowedRead,
        AllowedReadBytes,
        AllowedWrite,
        Decision,
        Deny,
        FlightDirectorDecisionOnAction,
        ForThisDriver;
import 'package:is_flight_rules/is_flight_rules.dart' show RefusedByRules;
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show Kind, TakeBody, TakeNonce, UserId;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show EntryId, TrajectoryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show Agency, FileDriverUser, NumberedSuit;
import 'package:test/test.dart';

import 'in_memory_logbook.dart';

ObjectId objectOf(String seed) => ObjectId.of(utf8.encode(seed));

final agency = Agency.parse('test')!;
final suit = NumberedSuit.of(agency, 1)!;
final otherSuit = NumberedSuit.of(agency, 2)!;
final driver = FileDriver(FileDriverUser.of(suit));
final trajectory = TrajectoryId.parse(objectOf('trajectory').hex)!;
final run = UnitRun.parse('0123456789abcdef0123456789abcdef')!;
final me = UserId.parse(1001)!;
final someoneElse = UserId.parse(1002)!;
final pathA = RelativePath('a');

/// The flight director's decision on a proposal of [action], built with
/// the factories the flight director uses: a read or write allowed to [on]'s
/// file driver (suit-1's by default), or denied when [deny]. `proposed` is the
/// proposal's entry id; [seed] makes proposals of one action differ.
({Uint8List body, EntryId proposed}) decided(
  Action<Object> action, {
  NumberedSuit? on,
  bool deny = false,
  String seed = '-',
}) {
  final stored = utf8.encode(
    '${ActionProposedByAgentLoop.kind}\n${objectOf(seed).hex}\n'
    '${action.proposal(at: ProposedForTheModelCall.at(0))}',
  );
  final to = FileDriver(FileDriverUser.of(on ?? suit));
  final validUntil = DateTime.utc(2099);
  final Decision decision = deny
      ? Deny.of(action, const RefusedByRules('not in these tests'), [])
      : switch (action) {
          ReadAction(:final path) => AllowedRead.of(
            path,
            by: null,
            driver: to,
            validUntil: validUntil,
            reliedOn: [],
          ),
          ReadBytesAction(:final path) => AllowedReadBytes.of(
            path,
            by: null,
            driver: to,
            validUntil: validUntil,
            reliedOn: [],
          ),
          WriteAction(:final file) => AllowedWrite.of(
            file,
            by: null,
            driver: to,
            validUntil: validUntil,
            reliedOn: [],
          ),
          _ => fail('these tests decide only file actions: $action'),
        };
  final entry = FlightDirectorDecisionOnAction.answering(
    stored,
    trajectory: trajectory,
    place: ProposedForTheModelCall.at(0),
    decision: decision,
  );
  return (body: entry.toEntryBody(), proposed: entry.proposed);
}

/// [entry] read by this suit's driver.
AllowedFileAction? readAllowed(Entry entry) =>
    AllowedFileAction.read(entry, driver);

/// The allow in [body], a decision addressed to this suit's driver, as the
/// flight director's codec for its outcome sees it.
A allowIn<A extends Allow<Object>>(Uint8List body) =>
    switch (FlightDirectorDecisionOnAction.readForDriver(body, driver)) {
      ForThisDriver(:final A allow) => allow,
      final other => fail('not an allow of $A to $driver: $other'),
    };

/// An entry as the logbook hands it over: header, then [body].
Entry entryOf(Kind kind, List<int> body, {ObjectId? previous}) {
  final recorded = Uint8List.fromList([
    ...utf8.encode('$kind\n${previous?.hex ?? '-'}\n'),
    ...body,
  ]);
  return Entry(
    id: ObjectId.of(recorded),
    kind: kind,
    previous: previous,
    trajectory: null,
    recorded: recorded,
  );
}

Entry decisionEntry(Uint8List body) =>
    entryOf(Kind.flightDirectorDecisionOnAction, body);

final entries = FileTakeEntries(driver: driver, run: run, user: me);

void main() {
  late Directory root;
  late FilesUnderRoot files;

  setUp(() {
    root = Directory.systemTemp.createTempSync('allowed_file_actions');
    files = FilesUnderRoot(root);
  });

  tearDown(() => root.deleteSync(recursive: true));

  group('AllowedFileAction.read', () {
    test('reads each file allow to its suit\'s driver, with the proposal it '
        'answers', () {
      final read = decided(ReadAction(pathA));
      final bytes = decided(ReadBytesAction(pathA));
      final write = decided(WriteAction(FileText(pathA, 'x')));
      expect(
        readAllowed(decisionEntry(read.body)),
        isA<AllowedFileRead>()
            .having((a) => a.path, 'path', pathA)
            .having((a) => a.proposed, 'proposed', read.proposed),
      );
      expect(
        readAllowed(decisionEntry(bytes.body)),
        isA<AllowedFileReadBytes>()
            .having((a) => a.path, 'path', pathA)
            .having((a) => a.proposed, 'proposed', bytes.proposed),
      );
      expect(
        readAllowed(decisionEntry(write.body)),
        isA<AllowedFileWrite>()
            .having((a) => a.file.path, 'path', pathA)
            .having((a) => a.file.text, 'text', 'x')
            .having((a) => a.proposed, 'proposed', write.proposed),
      );
    });

    test('skips a deny, another suit\'s allow, and an entry that is no '
        'decision', () {
      final denied = decided(ReadAction(pathA), deny: true);
      final theirs = decided(WriteAction(FileText(pathA, 'x')), on: otherSuit);
      expect(readAllowed(decisionEntry(denied.body)), isNull);
      expect(readAllowed(decisionEntry(theirs.body)), isNull);
      expect(
        readAllowed(
          entryOf(Kind.take, TakeBody(me, TakeNonce.generate()).encode()),
        ),
        isNull,
      );
    });

    test('throws a FormatException for a decision it can\'t read, which the '
        'take loop reports and skips', () {
      expect(
        () => readAllowed(decisionEntry(utf8.encode('not a decision'))),
        throwsFormatException,
      );
    });

    group('a write decision as the logbook holds its JSON', () {
      /// A write decision for this driver, with [path] and [text] put into
      /// its JSON as written: JSON escapes are read as JSON reads them.
      Uint8List writing({String path = 'a', String text = 'x'}) {
        final body = utf8.decode(
          decided(WriteAction(FileText(RelativePath('PATHMARK'), 'TEXTMARK')))
              .body,
        );
        return utf8.encode(
          body.replaceFirst('PATHMARK', path).replaceFirst('TEXTMARK', text),
        );
      }

      test(
        'throws a FormatException for a NUL in the path or a lone '
        'surrogate in the text, which would not reach the disk as written',
        () {
          for (final body in [
            writing(path: r'a\u0000b'),
            writing(text: r'\uD800x'),
            writing(text: r'x\uDC00'),
          ]) {
            expect(
              () => readAllowed(decisionEntry(body)),
              throwsFormatException,
            );
          }
        },
      );

      test('writes a surrogate pair sent as escapes, byte for byte', () async {
        final action = readAllowed(decisionEntry(writing(text: r'😀')))!;
        await carryOutAllowed(files, action);
        expect(
          File('${root.path}/a').readAsBytesSync(),
          utf8.encode('\u{1F600}'),
        );
      });
    });

    test('skips a decision for another suit\'s driver from its head alone, '
        'without reading the rest', () {
      // The head ends at the first empty line; what follows is replaced
      // with text no decision reader accepts.
      Uint8List withBrokenRest(Uint8List body) {
        final text = utf8.decode(body);
        final headEnds = text.indexOf('\n\n') + 2;
        expect(headEnds, greaterThan(1), reason: 'a head ending in a blank');
        return utf8.encode('${text.substring(0, headEnds)}not json\n');
      }

      final theirs = withBrokenRest(
        decided(WriteAction(FileText(pathA, 'x')), on: otherSuit).body,
      );
      final mine = withBrokenRest(
        decided(WriteAction(FileText(pathA, 'x'))).body,
      );
      expect(readAllowed(decisionEntry(theirs)), isNull);
      expect(() => readAllowed(decisionEntry(mine)), throwsFormatException);
    });
  });

  group('FileTakeEntries', () {
    test('serving names its driver and run, in the take loop\'s body', () {
      final (:kind, :body) = entries.serving;
      expect(kind, Kind.driverProcessServing);
      final serving = DriverProcessServing.fromEntryBody(body);
      expect(serving.driver, driver.name);
      expect(serving.run, run);
    });

    test('a take names this unit\'s user and the nonce, and reads back', () {
      final nonce = TakeNonce.generate();
      final (:kind, :body) = entries.take(nonce);
      expect(kind, Kind.take);
      final mine = entries.readTake(entryOf(kind, body));
      expect(mine?.byThisUnit, isTrue);
      expect(mine?.nonce, nonce);
      final theirs = entries.readTake(
        entryOf(Kind.take, TakeBody(someoneElse, nonce).encode()),
      );
      expect(theirs?.byThisUnit, isFalse);
      expect(
        entries.readTake(entryOf(Kind.take, utf8.encode('garbled'))),
        isNull,
      );
      expect(
        entries.readTake(decisionEntry(decided(ReadAction(pathA)).body)),
        isNull,
      );
    });

    test('only reads count as reads', () {
      AllowedFileAction actionOf(Uint8List body) =>
          readAllowed(decisionEntry(body))!;
      expect(
        entries.onlyReads(actionOf(decided(ReadAction(pathA)).body)),
        isTrue,
      );
      expect(
        entries.onlyReads(actionOf(decided(ReadBytesAction(pathA)).body)),
        isTrue,
      );
      expect(
        entries.onlyReads(
          actionOf(decided(WriteAction(FileText(pathA, 'x'))).body),
        ),
        isFalse,
      );
    });

    test('an outcome holds exactly what the flight director\'s codec writes '
        'for each allow', () async {
      // The codec's side runs each action on a twin root, so both see the
      // same files: a write run twice on one root would answer "replaced".
      final twinRoot = Directory.systemTemp.createTempSync('twin');
      addTearDown(() => twinRoot.deleteSync(recursive: true));
      final twin = FilesUnderRoot(twinRoot);
      final write = FileText(pathA, 'x');
      final outside = RelativePath('../a');
      final writing = decided(WriteAction(write)).body;
      final reading = decided(ReadAction(pathA)).body;
      final readingBytes = decided(ReadBytesAction(pathA)).body;
      final readingOutside = decided(ReadAction(outside), seed: 'outside').body;
      for (final (body, codecJson) in <(Uint8List, Future<Object?> Function())>[
        (
          writing,
          () async =>
              allowIn<AllowedWrite>(writing)
                  .outcomeToJson(await twin.write(write)),
        ),
        (
          reading,
          () async =>
              allowIn<AllowedRead>(reading)
                  .outcomeToJson(await twin.read(pathA)),
        ),
        (
          readingBytes,
          () async =>
              allowIn<AllowedReadBytes>(readingBytes)
                  .outcomeToJson(await twin.readBytes(pathA)),
        ),
        (
          readingOutside,
          () async =>
              allowIn<AllowedRead>(readingOutside)
                  .outcomeToJson(await twin.read(outside)),
        ),
      ]) {
        final action = readAllowed(decisionEntry(body))!;
        final ours = entries.outcome(
          action,
          await carryOutAllowed(files, action),
        );
        expect(ours.kind, Kind.outcomeOfProposedAction);
        expect(
          utf8.decode(ours.body),
          jsonEncode(
            outcomeOfProposedActionToJson(action.proposed, await codecJson()),
          ),
        );
      }
    });

    test('a write that stopped partway holds what the flight director\'s codec '
        'writes, with done known and unknown', () {
      final body = decided(WriteAction(FileText(pathA, 'x'))).body;
      final action = readAllowed(decisionEntry(body))!;
      for (final done in const [Wrote(replaced: true), null]) {
        final ours = entries.outcome(
          action,
          StoppedPartway(why: 'stopped', done: done?.toJson()),
        );
        expect(
          utf8.decode(ours.body),
          jsonEncode(
            outcomeOfProposedActionToJson(
              action.proposed,
              allowIn<AllowedWrite>(body)
                  .outcomeToJson(StoppedPartway(why: 'stopped', done: done)),
            ),
          ),
        );
      }
    });

    test('a write that cannot remove what it built is carried out as '
        'stopped partway, as the flight director\'s codec writes it', () async {
      // Leaves a stray file in the folder the write staged, then fails, so
      // the folder is not empty and cannot be removed.
      final leaving = FilesUnderRoot(
        root,
        writeFileBytes: (bytes, writeToFile) async {
          final staged = root.listSync().single;
          File('${staged.path}/stray').writeAsStringSync('');
          throw const FileSystemException('disk full');
        },
      );
      final body = decided(
        WriteAction(FileText(RelativePath('new/x.txt'), 'x')),
      ).body;
      final action = readAllowed(decisionEntry(body))!;
      final outcome = await carryOutAllowed(leaving, action);
      final why = switch (outcome) {
        StoppedPartway(:final why, done: null) => why,
        _ => fail('not stopped partway with nothing done: $outcome'),
      };
      expect(why, contains('which it could not remove'));
      expect(
        utf8.decode(entries.outcome(action, outcome).body),
        jsonEncode(
          outcomeOfProposedActionToJson(
            action.proposed,
            allowIn<AllowedWrite>(body)
                .outcomeToJson(StoppedPartway<Wrote>(why: why, done: null)),
          ),
        ),
      );
    });
  });

  group('OneFileActionAtATime', () {
    final action = readAllowed(decisionEntry(decided(ReadAction(pathA)).body))!;

    test(
      'carries out one action at a time, in the order handed over',
      () async {
        final started = <int>[];
        final finish = [Completer<void>(), Completer<void>()];
        var n = 0;
        final queue = OneFileActionAtATime(
          files,
          carryOut: (_, _) async {
            final mine = n++;
            started.add(mine);
            await finish[mine].future;
            return Ran(JsonValue.parse(mine));
          },
        );
        final first = queue.perform(action);
        final second = queue.perform(action);
        await pumpEventQueue();
        expect(started, [0]);
        finish[0].complete();
        expect(
          await first,
          isA<Ran<JsonValue>>().having((r) => r.output.toJson(), 'output', 0),
        );
        await pumpEventQueue();
        expect(started, [0, 1]);
        finish[1].complete();
        expect(
          await second,
          isA<Ran<JsonValue>>().having((r) => r.output.toJson(), 'output', 1),
        );
      },
    );

    test('an action that throws doesn\'t hold up the next', () async {
      var n = 0;
      final queue = OneFileActionAtATime(
        files,
        carryOut: (_, _) async => n++ == 0
            ? throw const FileSystemException('boom')
            : Ran(JsonValue.parse(1)),
      );
      final first = queue.perform(action);
      final second = queue.perform(action);
      await expectLater(first, throwsA(isA<FileSystemException>()));
      expect(await second, isA<Ran<JsonValue>>());
    });

    test('is alive unless the action in hand has taken the limit', () async {
      var now = Duration.zero;
      final finish = Completer<void>();
      final queue = OneFileActionAtATime(
        files,
        elapsed: () => now,
        carryOut: (_, _) async {
          await finish.future;
          return Ran(JsonValue.parse(null));
        },
      );
      const limit = Duration(seconds: 10);
      expect(queue.isAlive(limit), isTrue);
      final done = queue.perform(action);
      await pumpEventQueue();
      now = const Duration(seconds: 9);
      expect(queue.isAlive(limit), isTrue);
      now = const Duration(seconds: 10);
      expect(queue.isAlive(limit), isFalse);
      finish.complete();
      await done;
      expect(queue.isAlive(limit), isTrue);
    });
  });

  group('OneFileActionAtATime.stop', () {
    test('the action in hand finishes; one still waiting answers NothingRan, '
        'and is never carried out', () async {
      final action = readAllowed(
        decisionEntry(decided(WriteAction(FileText(pathA, 'x'))).body),
      )!;
      final finish = Completer<void>();
      var carriedOut = 0;
      final queue = OneFileActionAtATime(
        files,
        carryOut: (_, _) async {
          carriedOut++;
          await finish.future;
          return Ran(JsonValue.parse(null));
        },
      );
      final inHand = queue.perform(action);
      final waiting = queue.perform(action);
      await pumpEventQueue();
      queue.stop();
      finish.complete();
      expect(await inHand, isA<Ran<JsonValue>>());
      expect(
        await waiting,
        isA<NothingRan>().having((n) => n.why, 'why', contains('stopped')),
      );
      expect(carriedOut, 1);
    });
  });

  group('LogbookCallsInHand', () {
    const limit = Duration(seconds: 10);

    test('a write the logbook never answers stops the driver being alive, '
        'and an answered one counts no more', () async {
      var now = Duration.zero;
      final calls = LogbookCallsInHand(elapsed: () => now);
      final answer = Completer<WriteResult>();
      final write = calls.timing((kind, body, {previous}) => answer.future);
      final pending = write(Kind.take, const []);
      now = const Duration(seconds: 9);
      expect(calls.isAlive(limit), isTrue);
      now = const Duration(seconds: 10);
      expect(calls.isAlive(limit), isFalse);
      answer.complete(Written(objectOf('w')));
      await pending;
      expect(calls.isAlive(limit), isTrue);
    });

    test('a subscription that never delivers stops the driver being alive, '
        'until its first delivery', () async {
      var now = Duration.zero;
      final calls = LogbookCallsInHand(elapsed: () => now);
      final source = StreamController<Subscribed>();
      final subscribe = calls.timingFirstDelivery(
        ({kinds, from}) => source.stream,
      );
      final seen = <Subscribed>[];
      final sub = subscribe().listen(seen.add);
      addTearDown(sub.cancel);
      now = const Duration(seconds: 10);
      expect(calls.isAlive(limit), isFalse);
      source.add(const CaughtUp(null));
      await pumpEventQueue();
      expect(seen, hasLength(1));
      expect(calls.isAlive(limit), isTrue);
    });
  });

  test('LogbookCallsInHand: a subscription cancelled before it delivers '
      'counts no more, as when close cancels it', () async {
    var now = Duration.zero;
    final calls = LogbookCallsInHand(elapsed: () => now);
    final source = StreamController<Subscribed>();
    addTearDown(source.close);
    final sub = calls
        .timingFirstDelivery(({kinds, from}) => source.stream)()
        .listen((_) {});
    now = const Duration(seconds: 10);
    expect(calls.isAlive(const Duration(seconds: 10)), isFalse);
    await sub.cancel();
    expect(calls.isAlive(const Duration(seconds: 10)), isTrue);
  });

  test('LogbookCallsInHand: a subscribe that throws leaves the driver '
      'alive', () {
    var now = Duration.zero;
    final calls = LogbookCallsInHand(elapsed: () => now);
    final subscribe = calls.timingFirstDelivery(
      ({kinds, from}) => throw StateError('no socket'),
    );
    expect(subscribe, throwsStateError);
    now = const Duration(seconds: 10);
    expect(calls.isAlive(const Duration(seconds: 10)), isTrue);
  });

  group('the take loop', () {
    late InMemoryLogbook logbook;
    late DriverUnitTakeLoop<AllowedFileAction, JsonValue> loop;
    final problems = <TakeLoopProblem>[];

    setUp(() {
      problems.clear();
      logbook = InMemoryLogbook(reads: entries.kinds);
      loop = DriverUnitTakeLoop(
        entries: entries,
        subscribe: logbook.subscribe,
        write: logbook.write,
        perform: OneFileActionAtATime(files).perform,
        onProblem: problems.add,
      );
    });

    tearDown(() => loop.close());

    Future<ObjectId> allow(Uint8List body) async => switch (await logbook.write(
      Kind.flightDirectorDecisionOnAction,
      body,
    )) {
      Written(:final entry) => entry,
      final other => throw StateError('$other'),
    };

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 500 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(done(), isTrue);
    }

    /// [outcome]'s result, read as the loop that proposed it reads it.
    Outcome<O> outcomeIn<O extends Object>(
      Entry outcome,
      O Function(JsonValue output) outputFromJson,
    ) => Outcome.fromJson(
      (readOutcomeOfProposedAction(utf8.decode(outcome.body)) ??
              fail('not an outcome entry'))
          .result,
      outputFromJson,
    );

    Map<String, Object?> resultOf(Entry outcome) =>
        logbook.bodyOf(outcome)['result']
            as Map<String, Object?>; // cast-ok: test reads its own JSON

    test('serves, takes an allow to its suit, writes the file and records '
        'the outcome after its take', () async {
      final write = decided(WriteAction(FileText(pathA, 'hello')));
      final decision = await allow(write.body);
      unawaited(loop.run());
      await until(() => logbook.of(Kind.outcomeOfProposedAction).isNotEmpty);

      final [take] = logbook.of(Kind.take);
      final [serving] = logbook.of(Kind.driverProcessServing);
      expect(
        logbook.entries.indexOf(serving),
        lessThan(logbook.entries.indexOf(take)),
      );
      expect(take.previous, decision);
      expect(TakeBody.parse(take.body)?.user, me);
      expect(TakeBody.parse(take.body)?.nonce, loop.nonce);
      final [outcome] = logbook.of(Kind.outcomeOfProposedAction);
      expect(outcome.previous, take.id);
      expect(logbook.bodyOf(outcome)['proposed'], write.proposed.hex);
      expect(resultOf(outcome)['kind'], 'ran');
      expect(File('${root.path}/a').readAsStringSync(), 'hello');
      expect(problems, isEmpty);
    });

    test('leaves another suit\'s allow alone', () async {
      await allow(
        decided(WriteAction(FileText(pathA, 'theirs')), on: otherSuit).body,
      );
      final mine = decided(ReadAction(pathA), seed: 'mine');
      await allow(mine.body);
      unawaited(loop.run());
      await until(() => logbook.of(Kind.outcomeOfProposedAction).isNotEmpty);
      await pumpEventQueue();
      expect(logbook.of(Kind.take), hasLength(1));
      expect(
        logbook.bodyOf(
          logbook.of(Kind.outcomeOfProposedAction).single,
        )['proposed'],
        mine.proposed.hex,
      );
      expect(File('${root.path}/a').existsSync(), isFalse);
    });

    test('a write an earlier process took is recorded as maybe run, and '
        'never written again', () async {
      final decision = await allow(
        decided(WriteAction(FileText(pathA, 'again'))).body,
      );
      await logbook.write(
        Kind.take,
        TakeBody(me, TakeNonce.generate()).encode(),
        previous: decision,
      );
      unawaited(loop.run());
      await until(() => logbook.of(Kind.outcomeOfProposedAction).isNotEmpty);
      final result = resultOf(logbook.of(Kind.outcomeOfProposedAction).single);
      expect(result['kind'], 'stoppedPartway');
      expect(result['done'], isNull);
      expect(File('${root.path}/a').existsSync(), isFalse);
    });

    test('a read an earlier process took is read again', () async {
      File('${root.path}/a').writeAsStringSync('there');
      final decision = await allow(decided(ReadAction(pathA)).body);
      await logbook.write(
        Kind.take,
        TakeBody(me, TakeNonce.generate()).encode(),
        previous: decision,
      );
      unawaited(loop.run());
      await until(() => logbook.of(Kind.outcomeOfProposedAction).isNotEmpty);
      final result = resultOf(logbook.of(Kind.outcomeOfProposedAction).single);
      expect(result['kind'], 'ran');
      expect(result['output'], {
        'charactersReplaced': false,
        'kind': 'text',
        'text': 'there',
      });
    });

    test(
      'a file holding U+FDD0 is read with U+FFFD in its place and flagged, '
      'its outcome is recorded, and the loop goes on to the next action',
      () async {
        File('${root.path}/a')
            .writeAsBytesSync(utf8.encode('before\u{FDD0}after'));
        await allow(decided(ReadAction(pathA), seed: 'noncharacter').body);
        await allow(
          decided(WriteAction(FileText(RelativePath('b'), 'next'))).body,
        );
        unawaited(loop.run());
        await until(() => logbook.of(Kind.outcomeOfProposedAction).length == 2);
        final [read, write] = logbook.of(Kind.outcomeOfProposedAction);
        expect(
          outcomeIn(read, ReadResult.fromJson),
          isA<Ran<ReadResult>>().having(
            (r) => r.output,
            'output',
            isA<ReadText>()
                .having((t) => t.text, 'text', 'before\u{FFFD}after')
                .having((t) => t.charactersReplaced, 'replaced', isTrue),
          ),
        );
        expect(outcomeIn(write, Wrote.fromJson), isA<Ran<Wrote>>());
        expect(File('${root.path}/b').readAsStringSync(), 'next');
        expect(problems, isEmpty);
      },
    );

    test('an outcome that can\'t be encoded fails as an Exception, so the '
        'take loop records its fallback in its place', () async {
      final action = readAllowed(
        decisionEntry(decided(ReadAction(pathA)).body),
      )!;
      const unencodable = NothingRan('no \u{FDD0} here');
      expect(
        () => entries.outcome(action, unencodable),
        throwsA(isA<Exception>()),
      );
      final failing = DriverUnitTakeLoop<AllowedFileAction, JsonValue>(
        entries: entries,
        subscribe: logbook.subscribe,
        write: logbook.write,
        perform: (_) async => unencodable,
        onProblem: problems.add,
      );
      addTearDown(failing.close);
      await allow(decided(ReadAction(pathA)).body);
      unawaited(failing.run());
      await until(() => logbook.of(Kind.outcomeOfProposedAction).isNotEmpty);
      expect(
        outcomeIn(
          logbook.of(Kind.outcomeOfProposedAction).single,
          ReadResult.fromJson,
        ),
        isA<NothingRan>().having(
          (n) => n.why,
          'why',
          unencodableNothingRan.why,
        ),
      );
      expect(problems, [isA<OutcomeUnencodable>()]);
    });
  });
}
