import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_file_driver/is_file_driver.dart';
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_format/is_logbook_format.dart'
    show Kind, RefusedKindForUser;
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart';
import 'package:is_shapes/is_shapes.dart';
import 'package:test/test.dart';

/// A logbook in memory, keeping the rules the driver relies on: an entry is
/// its bytes, so the same bytes again are [AlreadyRecorded]; an entry naming
/// a previous that is not its chain's tip is [NotTip]; and, as the logbook's
/// read socket does from 0.7.0, a reader granted [reads] may subscribe only
/// to kinds it is granted, starting only after an entry it may see.
final class InMemoryLogbook {
  InMemoryLogbook({required this.reads});

  /// The kinds the reader is granted. Required, so no test can run without
  /// the grant check by leaving it out.
  final Set<Kind> reads;

  final entries = <Entry>[];
  final _chainOf = <ObjectId, ObjectId>{};
  final _tipOf = <ObjectId, ObjectId>{};
  final _live = <(StreamController<Subscribed>, Set<Kind>?)>[];

  /// What the next write answers instead of recording, when set.
  WriteResult? Function(Kind kind)? refuse;

  Future<WriteResult> write(
    Kind kind,
    List<int> body, {
    ObjectId? previous,
  }) async {
    if (refuse?.call(kind) case final refused?) return refused;
    final recorded = [
      ...utf8.encode('${kind.name}\n${previous?.hex ?? '-'}\n'),
      ...body,
    ];
    final id = ObjectId.of(Uint8List.fromList(recorded));
    if (_chainOf.containsKey(id)) return AlreadyRecorded(id);
    final ObjectId chain;
    if (previous == null) {
      chain = id;
    } else {
      chain = _chainOf[previous]!;
      if (_tipOf[chain] != previous) return NotTip(_tipOf[chain]!);
    }
    _chainOf[id] = chain;
    _tipOf[chain] = id;
    final entry = Entry(
      id: id,
      kind: kind,
      previous: previous,
      trajectory: null,
      recorded: Uint8List.fromList(recorded),
    );
    entries.add(entry);
    for (final (out, kinds) in _live) {
      if (kinds == null || kinds.contains(kind)) out.add(entry);
    }
    return Written(id);
  }

  Stream<Subscribed> subscribe({Set<Kind>? kinds, ObjectId? from}) {
    if (kinds == null || !reads.containsAll(kinds)) {
      return Stream.error(StateError('refused: kinds not granted'));
    }
    if (from != null &&
        !entries.any((e) => e.id == from && reads.contains(e.kind))) {
      return Stream.error(StateError('refused unknown ${from.hex}'));
    }
    final out = StreamController<Subscribed>();
    final start = from == null
        ? 0
        : entries.indexWhere((e) => e.id == from) + 1;
    for (final e in entries.skip(start)) {
      if (kinds.contains(e.kind)) out.add(e);
    }
    out.add(CaughtUp(entries.lastOrNull?.id));
    _live.add((out, kinds));
    return out.stream;
  }

  List<Entry> of(Kind kind) => entries.where((e) => e.kind == kind).toList();

  Map<String, Object?> bodyOf(Entry e) =>
      jsonDecode(utf8.decode(e.body))
          as Map<String, Object?>; // cast-ok: test reads its own JSON
}

final suit = Suit.parse('suit-1')!;
final otherSuit = Suit.parse('suit-2')!;
final run = Run.parse('0123456789abcdef0123456789abcdef')!;

void main() {
  late Directory root;
  late InMemoryLogbook logbook;
  late EntryId Function() nextProposal;

  setUp(() {
    root = Directory.systemTemp.createTempSync('fdl');
    logbook = InMemoryLogbook(reads: kindsTheFileDriverReads);
    var n = 0;
    nextProposal = () =>
        EntryId.parse(ObjectId.of(utf8.encode('proposal ${n++}')).hex)!;
  });
  tearDown(() => root.deleteSync(recursive: true));

  FileDriver driverFor({
    FilesUnderRoot? files,
    Duration Function()? elapsed,
    Run? runOf,
    WritesEntry? writeEntry,
    AnswersGrant answerGrant = answerOnAnotherIsolate,
  }) => FileDriver(
    suit: suit,
    run: runOf ?? run,
    files: files ?? FilesUnderRoot(root),
    writeEntry: writeEntry ?? logbook.write,
    subscribe: logbook.subscribe,
    elapsed: elapsed,
    answerGrant: answerGrant,
  );

  /// Writes a grant as the airlock does, extending a decision of its own.
  Future<(ObjectId grant, EntryId proposed)> grant(
    Suit to,
    Object? request,
  ) async {
    final proposed = nextProposal();
    final decision = switch (await logbook.write(
      Kind.parse('airlock-decision-on-action')!,
      utf8.encode('decided ${proposed.hex}'),
    )) {
      Written(:final entry) => entry,
      final other => throw StateError('$other'),
    };
    final written = await logbook.write(
      fileRequestGrantedKind,
      utf8.encode(
        jsonEncode({
          'proposed': proposed.hex,
          'suit': to.name,
          'request': request,
        }),
      ),
      previous: decision,
    );
    return (
      (written as Written).entry,
      proposed,
    ); // cast-ok: a fresh chain is always Written
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'never settled');
  }

  Object? writeOf(String path, String text) => {
    'kind': 'write',
    'file': {'path': path, 'text': text},
  };

  test('on a box with no pools, root\'s driver takes the grants naming root '
      'and leaves a pooled suit\'s alone', () async {
    expect(Suit.parse('root'), same(OneUser.root));
    unawaited(
      FileDriver(
        suit: OneUser.root,
        run: run,
        files: FilesUnderRoot(root),
        writeEntry: logbook.write,
        subscribe: logbook.subscribe,
      ).serve(),
    );
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
    expect(
      logbook.bodyOf(logbook.of(fileDriverServingKind).single)['suit'],
      'root',
    );
    await grant(suit, writeOf('pooled.txt', 'x'));
    await grant(OneUser.root, writeOf('mine.txt', 'x'));
    await until(() => logbook.of(outcomeOfProposedActionKind).isNotEmpty);
    expect(logbook.of(fileRequestTakenKind), hasLength(1));
    expect(File('${root.path}/mine.txt').existsSync(), isTrue);
    expect(File('${root.path}/pooled.txt').existsSync(), isFalse);
  });

  test('its reads grant is enough to serve, and the subscribed kinds alone '
      'are not: the subscription starts after its own serving', () async {
    // Every other test here runs under kindsTheFileDriverReads and takes
    // grants, so that grant is enough. Without serving in it, the logbook
    // refuses the subscription and the driver stops.
    final narrow = InMemoryLogbook(reads: kindsTheFileDriverSubscribesTo);
    final served = FileDriver(
      suit: suit,
      run: run,
      files: FilesUnderRoot(root),
      writeEntry: narrow.write,
      subscribe: narrow.subscribe,
    ).serve();
    await expectLater(served, throwsA(isA<StateError>()));

    expect(kindsTheFileDriverReads.map((k) => k.name).toSet(), {
      'file-request-granted',
      'file-driver-serving',
    });
    expect(
      kindsTheFileDriverReads.containsAll(kindsTheFileDriverSubscribesTo),
      isTrue,
    );
    expect(
      () => kindsTheFileDriverReads.add(fileRequestTakenKind),
      throwsUnsupportedError,
    );
    expect(kindsTheFileDriverWrites.map((k) => k.name).toSet(), {
      'file-driver-serving',
      'file-driver-stopped',
      'file-request-taken',
      'outcome-of-proposed-action',
    });
  });

  test('writes serving naming its suit and run', () async {
    unawaited(driverFor().serve());
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
    expect(logbook.bodyOf(logbook.of(fileDriverServingKind).single), {
      'suit': 'suit-1',
      'run': '0123456789abcdef0123456789abcdef',
    });
  });

  test('takes its suit\'s grant, carries it out and records the outcome '
      'extending its taken', () async {
    unawaited(driverFor().serve());
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
    final (granted, proposed) = await grant(suit, writeOf('a.txt', 'hello'));
    await until(() => logbook.of(outcomeOfProposedActionKind).isNotEmpty);

    final taken = logbook.of(fileRequestTakenKind).single;
    expect(taken.previous, granted);
    expect(logbook.bodyOf(taken), {'proposed': proposed.hex});
    final outcome = logbook.of(outcomeOfProposedActionKind).single;
    expect(outcome.previous, taken.id);
    expect(logbook.bodyOf(outcome), {
      'proposed': proposed.hex,
      'result': {
        'kind': 'ran',
        'output': {'replaced': false},
      },
    });
    expect(File('${root.path}/a.txt').readAsStringSync(), 'hello');
  });

  test('leaves another suit\'s grant alone, root\'s included', () async {
    unawaited(driverFor().serve());
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
    await grant(otherSuit, writeOf('theirs.txt', 'x'));
    await grant(OneUser.root, writeOf('roots.txt', 'x'));
    await grant(suit, writeOf('mine.txt', 'x'));
    await until(() => logbook.of(outcomeOfProposedActionKind).isNotEmpty);
    expect(logbook.of(fileRequestTakenKind), hasLength(1));
    expect(File('${root.path}/theirs.txt').existsSync(), isFalse);
    expect(File('${root.path}/roots.txt').existsSync(), isFalse);
    expect(File('${root.path}/mine.txt').existsSync(), isTrue);
  });

  test('never sees a grant from before its own serving', () async {
    await grant(suit, writeOf('before.txt', 'x'));
    unawaited(driverFor().serve());
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
    await grant(suit, writeOf('after.txt', 'x'));
    await until(() => logbook.of(outcomeOfProposedActionKind).isNotEmpty);
    expect(logbook.of(fileRequestTakenKind), hasLength(1));
    expect(File('${root.path}/before.txt').existsSync(), isFalse);
    expect(File('${root.path}/after.txt').existsSync(), isTrue);
  });

  test('a grant the airlock answered first is left alone', () async {
    // The airlock answers a grant it can't wait on by extending it; the
    // driver's taken then names a previous that is no longer the tip.
    final gate = Completer<void>();
    final files = FilesUnderRoot(root);
    final driver = FileDriver(
      suit: suit,
      run: run,
      files: files,
      writeEntry: logbook.write,
      subscribe: ({kinds, from}) =>
          logbook.subscribe(kinds: kinds, from: from).asyncMap((s) async {
            if (s is Entry) await gate.future;
            return s;
          }),
    );
    unawaited(driver.serve());
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
    final (granted, proposed) = await grant(suit, writeOf('late.txt', 'x'));
    await logbook.write(
      outcomeOfProposedActionKind,
      outcomeBody(proposed, {'kind': 'nothingRan', 'why': 'no driver'}),
      previous: granted,
    );
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(logbook.of(fileRequestTakenKind), isEmpty);
    expect(logbook.of(outcomeOfProposedActionKind), hasLength(1));
    expect(File('${root.path}/late.txt').existsSync(), isFalse);
  });

  test('a grant whose request doesn\'t decode is taken and answered '
      'NothingRan, naming the field', () async {
    unawaited(driverFor().serve());
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
    await grant(suit, {'kind': 'read', 'path': './a'});
    await until(() => logbook.of(outcomeOfProposedActionKind).isNotEmpty);
    final result = logbook.bodyOf(
      logbook.of(outcomeOfProposedActionKind).single,
    )['result'];
    expect(result, {
      'kind': 'nothingRan',
      'why': 'not a grant: `request.path` is not a normalised relative path',
    });
  });

  test('a grant for its suit with a key it doesn\'t know is still answered, '
      'NothingRan naming the key', () async {
    unawaited(driverFor().serve());
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
    final proposed = nextProposal();
    final written = await logbook.write(
      fileRequestGrantedKind,
      utf8.encode(
        jsonEncode({
          'proposed': proposed.hex,
          'suit': 'suit-1',
          'request': writeOf('extra.txt', 'x'),
          'added-later': true,
        }),
      ),
    );
    await until(() => logbook.of(outcomeOfProposedActionKind).isNotEmpty);
    // cast-ok: a fresh chain is always Written
    final granted = (written as Written).entry;
    expect(logbook.of(fileRequestTakenKind).single.previous, granted);
    expect(logbook.bodyOf(logbook.of(outcomeOfProposedActionKind).single), {
      'proposed': proposed.hex,
      'result': {
        'kind': 'nothingRan',
        'why': 'not a grant: `added-later` is not a field this decoder reads',
      },
    });
    expect(File('${root.path}/extra.txt').existsSync(), isFalse);
  });

  test('a body naming one key twice is never taken under either value, and '
      'serving goes on', () async {
    unawaited(driverFor().serve());
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
    final (first, second) = (nextProposal(), nextProposal());
    await logbook.write(
      fileRequestGrantedKind,
      utf8.encode(
        '{"proposed":"${first.hex}","suit":"suit-1",'
        '"request":${jsonEncode(writeOf('twice.txt', 'x'))},'
        '"proposed":"${second.hex}"}',
      ),
    );
    await grant(suit, writeOf('next.txt', 'x'));
    await until(() => logbook.of(outcomeOfProposedActionKind).isNotEmpty);
    expect(logbook.of(fileRequestTakenKind), hasLength(1));
    expect(File('${root.path}/twice.txt').existsSync(), isFalse);
    expect(File('${root.path}/next.txt').existsSync(), isTrue);
  });

  test(
    'an entry that isn\'t a grant is passed over, and serving goes on',
    () async {
      unawaited(driverFor().serve());
      await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
      await logbook.write(
        fileRequestGrantedKind,
        utf8.encode(jsonEncode({'proposed': 'not an id', 'suit': 'suit-1'})),
      );
      await grant(suit, writeOf('next.txt', 'x'));
      await until(() => logbook.of(outcomeOfProposedActionKind).isNotEmpty);
      expect(File('${root.path}/next.txt').existsSync(), isTrue);
    },
  );

  test(
    'stops when the logbook refuses its taken, carrying nothing out',
    () async {
      final driver = driverFor();
      final served = driver.serve();
      await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
      logbook.refuse = (kind) => kind == fileRequestTakenKind
          ? WriteResult.refused(RefusedKindForUser.forUid(kind, 1001)!)
          : null;
      await grant(suit, writeOf('refused.txt', 'x'));
      await expectLater(served, throwsA(isA<DriverStopped>()));
      expect(File('${root.path}/refused.txt').existsSync(), isFalse);
    },
  );

  test(
    'is alive while waiting, and not once a grant outlasts the limit',
    () async {
      var elapsed = Duration.zero;
      final writing = Completer<void>();
      final files = FilesUnderRoot(
        root,
        writeFileBytes: (bytes, writeToFile) async {
          await writing.future;
          writeToFile(bytes);
        },
      );
      // The completer can't cross to another isolate, so this write runs
      // on the test's own.
      final driver = driverFor(
        files: files,
        elapsed: () => elapsed,
        answerGrant: outcomeOfGrant,
      );
      const limit = Duration(seconds: 30);
      unawaited(driver.serve());
      await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
      expect(driver.isAlive(limit), isTrue);

      await grant(suit, writeOf('slow.txt', 'x'));
      await until(() => logbook.of(fileRequestTakenKind).isNotEmpty);
      elapsed += const Duration(seconds: 10);
      expect(driver.isAlive(limit), isTrue);
      elapsed += const Duration(seconds: 30);
      expect(driver.isAlive(limit), isFalse);

      writing.complete();
      await until(() => logbook.of(outcomeOfProposedActionKind).isNotEmpty);
      expect(driver.isAlive(limit), isTrue);
    },
  );

  test('a write that holds the disk for a second and a half leaves the '
      "driver's timers running", () async {
    final files = FilesUnderRoot(
      root,
      // sleep holds the isolate it runs on, as a slow kernel call does.
      writeFileBytes: (bytes, writeToFile) async {
        sleep(const Duration(milliseconds: 1500));
        writeToFile(bytes);
      },
    );
    final driver = driverFor(files: files);
    unawaited(driver.serve());
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);

    // The window's start and end count as ticks, so a timer held for the
    // whole write shows as one long gap, not as no gaps.
    final ticks = <Duration>[Duration.zero];
    final clock = Stopwatch()..start();
    final timer = Timer.periodic(
      const Duration(milliseconds: 50),
      (_) => ticks.add(clock.elapsed),
    );
    await grant(suit, writeOf('held.txt', 'x'));
    await until(() => logbook.of(outcomeOfProposedActionKind).isNotEmpty);
    timer.cancel();
    ticks.add(clock.elapsed);

    expect(File('${root.path}/held.txt').readAsStringSync(), 'x');
    expect(clock.elapsed, greaterThan(const Duration(milliseconds: 1500)));
    final gaps = [
      for (var i = 1; i < ticks.length; i++) ticks[i] - ticks[i - 1],
    ];
    expect(
      gaps.fold(Duration.zero, (a, b) => a > b ? a : b),
      lessThan(const Duration(milliseconds: 500)),
    );
  });

  test('is not alive once a logbook write on a grant outlasts the limit, '
      'before or after carrying it out', () async {
    for (final hung in [fileRequestTakenKind, outcomeOfProposedActionKind]) {
      final book = logbook = InMemoryLogbook(reads: kindsTheFileDriverReads);
      var elapsed = Duration.zero;
      final stuck = Completer<void>();
      final driver = driverFor(
        elapsed: () => elapsed,
        writeEntry: (kind, body, {previous}) async {
          if (kind == hung) await stuck.future;
          return book.write(kind, body, previous: previous);
        },
      );
      const limit = Duration(seconds: 30);
      unawaited(driver.serve());
      await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
      await grant(suit, writeOf('${hung.name}.txt', 'x'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(driver.isAlive(limit), isTrue, reason: hung.name);
      elapsed += const Duration(seconds: 31);
      expect(driver.isAlive(limit), isFalse, reason: hung.name);
      stuck.complete();
    }
  });

  test('is not alive once starting outlasts the limit, and alive once the '
      'subscription has caught up', () async {
    var elapsed = Duration.zero;
    final delivering = Completer<void>();
    final driver = FileDriver(
      suit: suit,
      run: run,
      files: FilesUnderRoot(root),
      writeEntry: logbook.write,
      subscribe: ({kinds, from}) =>
          Stream.fromFuture(delivering.future)
              .asyncExpand((_) => logbook.subscribe(kinds: kinds, from: from)),
      elapsed: () => elapsed,
    );
    const limit = Duration(seconds: 30);
    unawaited(driver.serve());
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
    expect(driver.isAlive(limit), isTrue);
    elapsed += const Duration(seconds: 31);
    expect(driver.isAlive(limit), isFalse);
    delivering.complete();
    await until(() => driver.isAlive(limit));
  });

  test('stops when its outcome is refused as not the tip: the airlock has '
      'answered for this run as stopped', () async {
    final held = Completer<void>();
    final served = driverFor(
      writeEntry: (kind, body, {previous}) async {
        if (kind == outcomeOfProposedActionKind) await held.future;
        return logbook.write(kind, body, previous: previous);
      },
    ).serve();
    await until(() => logbook.of(fileDriverServingKind).isNotEmpty);
    final (_, proposed) = await grant(suit, writeOf('raced.txt', 'x'));
    await until(() => logbook.of(fileRequestTakenKind).isNotEmpty);
    await logbook.write(
      outcomeOfProposedActionKind,
      outcomeBody(proposed, {'kind': 'stoppedPartway', 'why': 'x'}),
      previous: logbook.of(fileRequestTakenKind).single.id,
    );
    held.complete();
    await expectLater(served, throwsA(isA<DriverStopped>()));
  });

  test('two runs of one suit write two servings', () async {
    final again = Run.parse('fedcba9876543210fedcba9876543210')!;
    unawaited(driverFor().serve());
    await until(() => logbook.of(fileDriverServingKind).length == 1);
    unawaited(driverFor(runOf: again).serve());
    await until(() => logbook.of(fileDriverServingKind).length == 2);
    expect(
      logbook.of(fileDriverServingKind).map((e) => logbook.bodyOf(e)['run']),
      [run.id, again.id],
    );
  });
}
