import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_airlock_api/is_airlock_api.dart'
    hide
        DriverProcessServing,
        FileDriver,
        OtherDriverProcessServing,
        UnitRun,
        fileDriverOf,
        outcomeOfProposedActionToJson;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart';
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
    show FileText, Wrote;
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_format/is_logbook_format.dart'
    show Kind, TakeBody, TakeNonce, UserId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart' show Suit;
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:is_shapes/is_shapes.dart' show EntryId, TrajectoryId;
import 'package:test/test.dart';

import 'in_memory_logbook.dart';

ObjectId objectOf(String seed) => ObjectId.of(utf8.encode(seed));

final suit = Suit.parse('suit-1')!;
final otherSuit = Suit.parse('suit-2')!;
final driver = FileDriver(suit);
final trajectory = TrajectoryId.parse(objectOf('trajectory').hex)!;
final run = UnitRun.parse('0123456789abcdef0123456789abcdef')!;
final me = UserId.parse(1001)!;
final someoneElse = UserId.parse(1002)!;
final pathA = RelativePath('a');

/// The airlock's decision on a proposal to run [program] on [input], made
/// as the airlock makes it, on a trajectory of [on] (suit-1 by default): a
/// read or write is allowed, or denied when [deny]. `proposed` is the
/// proposal's entry id; [seed] makes proposals of one input differ.
({Uint8List body, EntryId proposed}) decided<I, O extends Object>(
  Program<I, O> program,
  I input, {
  Suit? on,
  bool deny = false,
  String seed = '-',
}) {
  final stored = utf8.encode(
    '${ActionProposedByAgentLoop.kind}\n${objectOf(seed).hex}\n'
    '${program.proposal(input, at: ProposedForTheModelCall.at(0))}',
  );
  final proposal = switch (ProposalToDecide.read(stored, (
    id: trajectory,
    suit: on ?? suit,
    reply: null,
  ))) {
    final ProposalToDecide p => p,
    NotAProposalToDecide(:final why) => fail('not a proposal: $why'),
  };
  const refused = Refuse(RefusedByRules('not in these tests'));
  final decision = proposal.decided(
    validUntil: DateTime.utc(2099),
    blocked: {},
    modelDriverOf: (_) => null,
    onRead: (_) => deny ? refused : const GrantRead(by: null),
    onWrite: (_) => deny ? refused : const GrantWrite(by: null),
    onStart: (_) => refused,
    onWebRequests: (_) => refused,
    onFetch: (_) => refused,
    onModelCall: (_) => refused,
    onReply: (_) => refused,
  );
  return (body: decision.toEntryBody(), proposed: proposal.id);
}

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
    entryOf(Kind.airlockDecisionOnAction, body);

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
      final read = decided(Program.read, pathA);
      final bytes = decided(Program.readBytes, pathA);
      final write = decided(Program.write, FileText(pathA, 'x'));
      expect(
        AllowedFileAction.read(decisionEntry(read.body), driver),
        isA<AllowedFileRead>()
            .having((a) => a.path, 'path', pathA)
            .having((a) => a.proposed, 'proposed', read.proposed),
      );
      expect(
        AllowedFileAction.read(decisionEntry(bytes.body), driver),
        isA<AllowedFileReadBytes>()
            .having((a) => a.path, 'path', pathA)
            .having((a) => a.proposed, 'proposed', bytes.proposed),
      );
      expect(
        AllowedFileAction.read(decisionEntry(write.body), driver),
        isA<AllowedFileWrite>()
            .having((a) => a.file.path, 'path', pathA)
            .having((a) => a.file.text, 'text', 'x')
            .having((a) => a.proposed, 'proposed', write.proposed),
      );
    });

    test('skips a deny, another suit\'s allow, and an entry that is no '
        'decision', () {
      final denied = decided(Program.read, pathA, deny: true);
      final theirs = decided(
        Program.write,
        FileText(pathA, 'x'),
        on: otherSuit,
      );
      expect(
        AllowedFileAction.read(decisionEntry(denied.body), driver),
        isNull,
      );
      expect(
        AllowedFileAction.read(decisionEntry(theirs.body), driver),
        isNull,
      );
      expect(
        AllowedFileAction.read(
          entryOf(Kind.take, TakeBody(me, TakeNonce.generate()).encode()),
          driver,
        ),
        isNull,
      );
    });

    test('throws a FormatException for a decision it can\'t read, which the '
        'take loop reports and skips', () {
      expect(
        () => AllowedFileAction.read(
          decisionEntry(utf8.encode('not a decision')),
          driver,
        ),
        throwsFormatException,
      );
    });
  });

  group('FileTakeEntries', () {
    test('serving names its driver and run, in the airlock\'s body', () {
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
        entries.readTake(decisionEntry(decided(Program.read, pathA).body)),
        isNull,
      );
    });

    test('only reads count as reads', () {
      AllowedFileAction actionOf(Uint8List body) =>
          AllowedFileAction.read(decisionEntry(body), driver)!;
      expect(
        entries.onlyReads(actionOf(decided(Program.read, pathA).body)),
        isTrue,
      );
      expect(
        entries.onlyReads(actionOf(decided(Program.readBytes, pathA).body)),
        isTrue,
      );
      expect(
        entries.onlyReads(
          actionOf(decided(Program.write, FileText(pathA, 'x')).body),
        ),
        isFalse,
      );
    });

    test('an outcome holds exactly what the airlock\'s codec writes for each '
        'program', () async {
      // The airlock's side runs each action on a twin root, so both see the
      // same files: a write run twice on one root would answer "replaced".
      final twinRoot = Directory.systemTemp.createTempSync('twin');
      addTearDown(() => twinRoot.deleteSync(recursive: true));
      final twin = FilesUnderRoot(twinRoot);
      final write = FileText(pathA, 'x');
      final outside = RelativePath('../a');
      for (final (body, airlockJson)
          in <(Uint8List, Future<Object?> Function())>[
            (
              decided(Program.write, write).body,
              () async => Program.write.outcomeToJson(await twin.write(write)),
            ),
            (
              decided(Program.read, pathA).body,
              () async => Program.read.outcomeToJson(await twin.read(pathA)),
            ),
            (
              decided(Program.readBytes, pathA).body,
              () async =>
                  Program.readBytes.outcomeToJson(await twin.readBytes(pathA)),
            ),
            (
              decided(Program.read, outside, seed: 'outside').body,
              () async => Program.read.outcomeToJson(await twin.read(outside)),
            ),
          ]) {
        final action = AllowedFileAction.read(decisionEntry(body), driver)!;
        final ours = entries.outcome(
          action,
          await carryOutAllowed(files, action),
        );
        expect(ours.kind, Kind.outcomeOfProposedAction);
        expect(
          utf8.decode(ours.body),
          jsonEncode(
            outcomeOfProposedActionToJson(action.proposed, await airlockJson()),
          ),
        );
      }
    });

    test('a write that stopped partway holds what the airlock\'s codec writes, '
        'with done known and unknown', () {
      final action = AllowedFileAction.read(
        decisionEntry(decided(Program.write, FileText(pathA, 'x')).body),
        driver,
      )!;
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
              Program.write.outcomeToJson(
                StoppedPartway(why: 'stopped', done: done),
              ),
            ),
          ),
        );
      }
    });

    test('a write that cannot remove what it built is carried out as '
        'stopped partway, as the airlock\'s codec writes it', () async {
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
      final action = AllowedFileAction.read(
        decisionEntry(
          decided(Program.write, FileText(RelativePath('new/x.txt'), 'x')).body,
        ),
        driver,
      )!;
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
            Program.write.outcomeToJson(
              StoppedPartway<Wrote>(why: why, done: null),
            ),
          ),
        ),
      );
    });
  });

  group('OneFileActionAtATime', () {
    final action = AllowedFileAction.read(
      decisionEntry(decided(Program.read, pathA).body),
      driver,
    )!;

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
      final action = AllowedFileAction.read(
        decisionEntry(decided(Program.write, FileText(pathA, 'x')).body),
        driver,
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

    Future<ObjectId> allow(Uint8List body) async =>
        switch (await logbook.write(Kind.airlockDecisionOnAction, body)) {
          Written(:final entry) => entry,
          final other => throw StateError('$other'),
        };

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 500 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(done(), isTrue);
    }

    Map<String, Object?> resultOf(Entry outcome) =>
        logbook.bodyOf(outcome)['result']
            as Map<String, Object?>; // cast-ok: test reads its own JSON

    test('serves, takes an allow to its suit, writes the file and records '
        'the outcome after its take', () async {
      final write = decided(Program.write, FileText(pathA, 'hello'));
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
        decided(Program.write, FileText(pathA, 'theirs'), on: otherSuit).body,
      );
      final mine = decided(Program.read, pathA, seed: 'mine');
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
        decided(Program.write, FileText(pathA, 'again')).body,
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
      final decision = await allow(decided(Program.read, pathA).body);
      await logbook.write(
        Kind.take,
        TakeBody(me, TakeNonce.generate()).encode(),
        previous: decision,
      );
      unawaited(loop.run());
      await until(() => logbook.of(Kind.outcomeOfProposedAction).isNotEmpty);
      final result = resultOf(logbook.of(Kind.outcomeOfProposedAction).single);
      expect(result['kind'], 'ran');
      expect(result['output'], {'kind': 'text', 'text': 'there'});
    });
  });
}
