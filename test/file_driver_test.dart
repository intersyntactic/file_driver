import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart';
import 'package:is_file_driver/is_file_driver.dart';
import 'package:is_file_driver/src/kernel_files.dart'
    show NameInFolder, OpenFolder;
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:test/test.dart';

final uid = int.parse((Process.runSync('id', ['-u']).stdout as String).trim());

/// The group id of the file at [path], not following a link.
int groupOf(String path) => int.parse(
  (Process.runSync('stat', [
            if (Platform.isMacOS) ...['-f', '%g'] else ...['-c', '%g'],
            path,
          ]).stdout
          as String)
      .trim(),
);

void main() {
  late Directory base;
  late Directory root;
  late Directory outside;
  late FilesUnderRoot files;

  setUp(() async {
    base = await Directory.systemTemp.createTemp('fd');
    root = Directory('${base.path}/suit')..createSync();
    outside = Directory('${base.path}/other')..createSync();
    File('${outside.path}/case.txt').writeAsStringSync('another mission');
    files = FilesUnderRoot(root, maxBytes: 64);
  });
  tearDown(() => base.deleteSync(recursive: true));

  /// Every file and folder under [base] that is not under [root], so a test
  /// can show that nothing outside the root was created or changed.
  Map<String, String> outsideTheRoot() => {
    for (final e in base.listSync(recursive: true, followLinks: false))
      if (!e.path.startsWith('${root.path}/') && e.path != root.path)
        e.path: switch (e.statSync().type) {
          FileSystemEntityType.file => File(e.path).readAsStringSync(),
          final type => '$type',
        },
  };

  Future<String> readText(String path) async =>
      switch (await files.read(RelativePath(path))) {
        Ran(output: ReadText(:final text)) => text,
        final other => fail('$path: $other'),
      };

  String nothingRan(Outcome<Object?> outcome) => switch (outcome) {
    NothingRan(:final why) => why,
    Ran(:final output) => fail('ran: $output'),
    StoppedPartway(:final why) => fail('stopped partway: $why'),
  };

  /// Checking the check is not checking the write: these assert what is on
  /// the disk after the write, since a check can be right about a path and
  /// creating its folders can still change the disk it reasoned about.
  group('a path that leaves the root by its text', () {
    for (final rel in const [
      'q1/../../victim.txt',
      'q2/./../../victim.txt',
      'a/b/../../../victim.txt',
      '../victim.txt',
      '../other/case.txt',
    ]) {
      test('"$rel" is refused, and nothing outside is touched', () async {
        final before = outsideTheRoot();
        nothingRan(await files.write(FileText(RelativePath(rel), 'PWNED')));
        nothingRan(await files.read(RelativePath(rel)));
        nothingRan(await files.readBytes(RelativePath(rel)));
        expect(outsideTheRoot(), before);
      });
    }

    // The two below pin the caller's side: RelativePath normalises when it
    // is built, so the driver only ever sees the normal form. The driver
    // refuses a raw `..` or leading `/` in a grant (see 'answer').
    test('a caller\'s .. that lands back inside is sent normalised', () async {
      await files.write(FileText(RelativePath('gone/../kept.txt'), 'x'));
      expect(File('${root.path}/kept.txt').readAsStringSync(), 'x');
    });

    test('a caller\'s absolute path is sent under the root', () async {
      await files.write(FileText(RelativePath('/etc/hosts'), 'x'));
      expect(File('${root.path}/etc/hosts').readAsStringSync(), 'x');
    });
  });

  group('a path that leaves the root through a symlink', () {
    test('a link to a folder outside: read and write refused', () async {
      Link('${root.path}/out').createSync(outside.path);
      final before = outsideTheRoot();
      final why = nothingRan(await files.read(RelativePath('out/case.txt')));
      expect(why, 'out/case.txt is outside the root');
      nothingRan(await files.readBytes(RelativePath('out/case.txt')));
      nothingRan(
        await files.write(FileText(RelativePath('out/case.txt'), 'x')),
      );
      nothingRan(await files.write(FileText(RelativePath('out/new/x'), 'x')));
      expect(outsideTheRoot(), before);
    });

    test('a link to a file outside: read and write refused', () async {
      Link('${root.path}/notes.txt').createSync('${outside.path}/case.txt');
      final before = outsideTheRoot();
      nothingRan(await files.read(RelativePath('notes.txt')));
      nothingRan(await files.write(FileText(RelativePath('notes.txt'), 'x')));
      expect(outsideTheRoot(), before);
    });

    test('a dangling link outward: the write does not create it', () async {
      Link('${root.path}/plant').createSync('${outside.path}/planted.txt');
      nothingRan(await files.write(FileText(RelativePath('plant'), 'x')));
      expect(File('${outside.path}/planted.txt').existsSync(), isFalse);
    });

    test('a relative link that climbs out is refused', () async {
      Link('${root.path}/up').createSync('../other');
      nothingRan(await files.read(RelativePath('up/case.txt')));
    });

    test('a link that stays inside is followed', () async {
      Directory('${root.path}/real').createSync();
      Link('${root.path}/alias').createSync('real');
      await files.write(FileText(RelativePath('alias/a.txt'), 'in'));
      expect(File('${root.path}/real/a.txt').readAsStringSync(), 'in');
      expect(await readText('alias/a.txt'), 'in');
    });

    test('a link that climbs and lands back inside is followed', () async {
      Directory('${root.path}/a/b').createSync(recursive: true);
      Directory('${root.path}/c').createSync();
      Link('${root.path}/a/b/sib').createSync('../../c');
      await files.write(FileText(RelativePath('a/b/sib/x.txt'), 'in'));
      expect(File('${root.path}/c/x.txt').readAsStringSync(), 'in');
    });

    // The kernel resolves beneath the root and refuses every absolute link,
    // even one that names a place inside it: the text names where the root
    // happens to be mounted, which the driver does not trust.
    test('an absolute link is refused, even one that lands inside', () async {
      File('${root.path}/real.txt').writeAsStringSync('kept');
      Link('${root.path}/abs.txt').createSync('${root.path}/real.txt');
      expect(
        nothingRan(await files.read(RelativePath('abs.txt'))),
        'abs.txt is outside the root',
      );
      nothingRan(await files.write(FileText(RelativePath('abs.txt'), 'x')));
      expect(File('${root.path}/real.txt').readAsStringSync(), 'kept');
    });

    test('a link to nothing inside: the write is refused and the link kept, '
        'with nothing made where it points', () async {
      Link('${root.path}/dangle').createSync('nowhere.txt');
      expect(
        nothingRan(await files.write(FileText(RelativePath('dangle'), 'x'))),
        'dangle is a link to nothing',
      );
      expect(Link('${root.path}/dangle').targetSync(), 'nowhere.txt');
      expect(File('${root.path}/nowhere.txt').existsSync(), isFalse);
      expect(
        await files.read(RelativePath('dangle')),
        isA<Ran<ReadResult>>().having(
          (r) => r.output,
          'output',
          isA<ReadMissing>(),
        ),
      );
    });

    test('a link loop is refused, not thrown', () async {
      Link('${root.path}/loop').createSync('loop');
      nothingRan(await files.read(RelativePath('loop')));
      nothingRan(await files.read(RelativePath('loop/x')));
      nothingRan(await files.write(FileText(RelativePath('loop'), 'x')));
      nothingRan(await files.write(FileText(RelativePath('loop/x'), 'x')));
    });
  });

  group('what is not a regular file', () {
    late String fifo;
    setUp(() {
      fifo = '${root.path}/pipe';
      expect(Process.runSync('mkfifo', [fifo]).exitCode, 0);
    });

    // Opening a named pipe waits for its other end; these would hang.
    test('a named pipe is refused at once, read or write', () async {
      expect(
        nothingRan(await files.read(RelativePath('pipe'))),
        'pipe is not a regular file',
      );
      nothingRan(await files.write(FileText(RelativePath('pipe'), 'x')));
      expect(
        FileSystemEntity.typeSync(fifo, followLinks: false),
        FileSystemEntityType.pipe,
      );
    }, timeout: const Timeout(Duration(seconds: 5)));

    test('a named pipe on the way to a file is refused at once', () async {
      nothingRan(await files.read(RelativePath('pipe/x')));
      nothingRan(await files.write(FileText(RelativePath('pipe/x'), 'x')));
      nothingRan(await files.write(FileText(RelativePath('pipe/x/y'), 'x')));
    }, timeout: const Timeout(Duration(seconds: 5)));

    test(
      'a named pipe with a reader is refused too, and gets nothing',
      () async {
        // Opened without waiting for a writer, as dart:io cannot.
        final folder = OpenFolder.at(root);
        final reader = folder.fileBeneath(
          RelativePath('pipe'),
          forWriting: false,
        );
        addTearDown(() {
          reader.close();
          folder.close();
        });
        expect(
          nothingRan(await files.write(FileText(RelativePath('pipe'), 'x'))),
          'pipe is not a regular file',
        );
        expect(reader.readUpTo(10), isEmpty);
      },
      timeout: const Timeout(Duration(seconds: 5)),
    );
  });

  group('read', () {
    // The driver's read is the file, not a tool's view of its lines: its
    // text, encoded again, is the bytes on disk.
    const bom = [0xEF, 0xBB, 0xBF];
    for (final (name, bytes) in const [
      (
        'CRLF, a lone CR, LF, no newline at the end',
        [
          0x61, 0x0D, 0x0A, 0x62, 0x0D, 0x63, 0x0A, 0x64, //
        ],
      ),
      ('a BOM and CRLF', [...bom, 0x61, 0x0D, 0x0A, 0x62]),
      ('a BOM and nothing else', bom),
      ('two BOMs', [...bom, ...bom, 0x68, 0x69]),
      ('a BOM mid-file', [0x68, ...bom, 0x69]),
      ('an empty file', <int>[]),
      ('a NUL byte', [0x68, 0x00, 0x69]),
      (
        'two-, three- and four-byte characters',
        [
          0xC3, 0xA9, 0xE2, 0x82, 0xAC, 0xF0, 0x9F, 0x98, 0x80, //
        ],
      ),
    ]) {
      test('returns the exact text: $name', () async {
        File('${root.path}/f').writeAsBytesSync(bytes);
        expect(utf8.encode(await readText('f')), bytes);
      });
    }

    for (final (name, bytes) in const [
      ('half a BOM', [0xEF, 0xBB, 0x68]),
      ('a BOM then a byte UTF-8 never has', [...bom, 0xFF]),
      ('UTF-16 with its BOM', [0xFF, 0xFE, 0x68, 0x00]),
      ('Latin-1', [0x63, 0x61, 0x66, 0xE9]),
      ('a character cut off at the end', [0x68, 0xE2, 0x82]),
    ]) {
      test('refuses what is not UTF-8: $name', () async {
        File('${root.path}/f').writeAsBytesSync(bytes);
        expect(
          nothingRan(await files.read(RelativePath('f'))),
          contains('UTF-8'),
        );
      });
    }

    test('a read then a write leaves a BOM file as it was', () async {
      final bytes = [...bom, 0x61, 0x0D, 0x0A];
      File('${root.path}/f').writeAsBytesSync(bytes);
      await files.write(FileText(RelativePath('f'), await readText('f')));
      expect(File('${root.path}/f').readAsBytesSync(), bytes);
    });

    test('a write then a read give back the same text', () async {
      const text = 'a\r\nb\r\né\u{1F600}';
      await files.write(FileText(RelativePath('rt.txt'), text));
      expect(await readText('rt.txt'), text);
      expect(File('${root.path}/rt.txt').readAsBytesSync(), utf8.encode(text));
    });

    test('refuses a file that is not UTF-8, naming it', () async {
      File('${root.path}/bin.dat').writeAsBytesSync([0x50, 0x4b, 0xff, 0xfe]);
      expect(
        nothingRan(await files.read(RelativePath('bin.dat'))),
        'bin.dat is not UTF-8 text',
      );
    });

    test('finds nothing where there is no file', () async {
      final read = await files.read(RelativePath('none.txt'));
      expect((read as Ran<ReadResult>).output, isA<ReadMissing>());
    });

    test('refuses a folder', () async {
      expect(nothingRan(await files.read(RelativePath.root)), ' is a folder');
    });
  });

  group('readBytes', () {
    test('returns the exact bytes, UTF-8 or not', () async {
      final bytes = Uint8List.fromList([0x50, 0x4b, 0x03, 0x04, 0xff, 0x00]);
      File('${root.path}/a.docx').writeAsBytesSync(bytes);
      final read = await files.readBytes(RelativePath('a.docx'));
      expect(((read as Ran<BytesReadResult>).output as ReadBytes).bytes, bytes);
    });

    test('finds nothing where there is no file', () async {
      final read = await files.readBytes(RelativePath('none'));
      expect((read as Ran<BytesReadResult>).output, isA<ReadMissing>());
    });
  });

  group('the size cap', () {
    test('a file of exactly the cap is read; one byte more is not', () async {
      File('${root.path}/at').writeAsStringSync('x' * 64);
      File('${root.path}/over').writeAsStringSync('x' * 65);
      expect(await readText('at'), 'x' * 64);
      expect(
        nothingRan(await files.readBytes(RelativePath('over'))),
        'over is larger than 64 bytes',
      );
      nothingRan(await files.read(RelativePath('over')));
    });

    test('a text over the cap is not written, in part or at all', () async {
      nothingRan(await files.write(FileText(RelativePath('big'), 'x' * 65)));
      expect(File('${root.path}/big').existsSync(), isFalse);
    });

    test('counts bytes, not characters', () async {
      // 22 four-byte characters are 88 bytes.
      final why = nothingRan(
        await files.write(FileText(RelativePath('e'), '\u{1F600}' * 22)),
      );
      expect(why, contains('larger than 64 bytes'));
    });
  });

  group('write', () {
    test(
      'creates the folders it is in, and says it replaced nothing',
      () async {
        final wrote = await files.write(
          FileText(RelativePath('lib/src/new.dart'), 'x'),
        );
        expect((wrote as Ran<Wrote>).output.replaced, isFalse);
        expect(File('${root.path}/lib/src/new.dart').readAsStringSync(), 'x');
      },
    );

    test('says when it replaced a file', () async {
      await files.write(FileText(RelativePath('a'), 'one'));
      final wrote = await files.write(FileText(RelativePath('a'), 'two'));
      expect((wrote as Ran<Wrote>).output.replaced, isTrue);
      expect(File('${root.path}/a').readAsStringSync(), 'two');
    });

    test('refuses a folder', () async {
      Directory('${root.path}/dir').createSync();
      expect(
        nothingRan(await files.write(FileText(RelativePath('dir'), 'x'))),
        'dir is a folder',
      );
    });

    test('replaces the file whole: one open on the old file reads the old '
        'text after', () async {
      final old = File('${root.path}/a')..writeAsStringSync('old text');
      final opened = old.openSync();
      addTearDown(opened.closeSync);
      await files.write(FileText(RelativePath('a'), 'new'));
      expect(utf8.decode(opened.readSync(100)), 'old text');
      expect(old.readAsStringSync(), 'new');
    });

    test('leaves nothing beside the file', () async {
      await files.write(FileText(RelativePath('d/a'), 'one'));
      await files.write(FileText(RelativePath('d/a'), 'two'));
      expect(Directory('${root.path}/d').listSync().map((e) => e.path), [
        '${root.path}/d/a',
      ]);
    });

    test('gives what it makes group read and write, whatever the umask: '
        'files 0660, folders 2770', () async {
      await files.write(FileText(RelativePath('m/n/f.txt'), 'x'));
      String mode(String rel) =>
          (FileStat.statSync('${root.path}/$rel').mode & 0xFFF).toRadixString(
            8,
          );
      expect(mode('m/n/f.txt'), '660');
      expect(mode('m'), '2770');
      expect(mode('m/n'), '2770');
    });

    // The replacement is the driver's, so the suit reaches it through the
    // group: the group gets what the owner had, and keeps what it had.
    for (final (old, replaced) in const [
      ('600', '660'),
      ('620', '660'),
      ('640', '660'),
      ('660', '660'),
      ('755', '775'),
      ('760', '770'),
      ('764', '774'),
      ('775', '775'),
    ]) {
      test(
        'gives the group what the owner had: $old becomes $replaced',
        () async {
          final f = File('${root.path}/p')..writeAsStringSync('x');
          Process.runSync('chmod', [old, f.path]);
          await files.write(FileText(RelativePath('p'), 'y'));
          expect(f.readAsStringSync(), 'y');
          expect((f.statSync().mode & 0x1FF).toRadixString(8), replaced);
        },
      );
    }

    test('drops setuid, setgid and sticky from the file it replaces', () async {
      final f = File('${root.path}/s')..writeAsStringSync('x');
      Process.runSync('chmod', ['7755', f.path]);
      expect((f.statSync().mode & 0xE00).toRadixString(8), isNot('0'));
      await files.write(FileText(RelativePath('s'), 'y'));
      expect((f.statSync().mode & 0xFFF).toRadixString(8), '775');
    });

    group('groups', () {
      // A group this user is in that a file made here does not get by
      // default, or null when it is in only one.
      int? otherGroup() {
        final probe = File('${root.path}/.probe')..writeAsStringSync('');
        final made = groupOf(probe.path);
        probe.deleteSync();
        final mine = (Process.runSync('id', ['-G']).stdout as String)
            .trim()
            .split(' ')
            .map(int.parse);
        return mine.where((g) => g != made).firstOrNull;
      }

      test('keeps the group of the file it replaces', () async {
        final other = otherGroup();
        if (other == null) return markTestSkipped('in only one group');
        final f = File('${root.path}/g.txt')..writeAsStringSync('x');
        Process.runSync('chgrp', ['$other', f.path]);
        await files.write(FileText(RelativePath('g.txt'), 'y'));
        expect(f.readAsStringSync(), 'y');
        expect(groupOf(f.path), other);
      });

      test('gives a new file and new folders their folder\'s group, '
          'even with setgid cleared', () async {
        final other = otherGroup();
        if (other == null) return markTestSkipped('in only one group');
        final folder = Directory('${root.path}/g')..createSync();
        Process.runSync('chgrp', ['$other', folder.path]);
        // A numeric mode leaves setgid on a Linux folder; g-s clears it.
        Process.runSync('chmod', ['g-s', folder.path]);
        await files.write(FileText(RelativePath('g/new.txt'), 'x'));
        await files.write(FileText(RelativePath('g/h/i.txt'), 'x'));
        expect(groupOf('${folder.path}/new.txt'), other);
        expect(groupOf('${folder.path}/h'), other);
        expect(groupOf('${folder.path}/h/i.txt'), other);
      });
    });

    test(
      'refuses a file the suit cannot write, and leaves it as it was',
      () async {
        final f = File('${root.path}/ro')..writeAsStringSync('kept');
        Process.runSync('chmod', ['444', f.path]);
        addTearDown(() => Process.runSync('chmod', ['644', f.path]));
        expect(
          nothingRan(await files.write(FileText(RelativePath('ro'), 'x'))),
          startsWith('ro: '),
        );
        expect(f.readAsStringSync(), 'kept');
        expect(root.listSync().map((e) => e.path), [f.path]);
      },
      // Root can write any file, so there is nothing to refuse.
      skip: uid == 0,
    );

    test('writes through a link inside the root, keeping the link', () async {
      File('${root.path}/real.txt').writeAsStringSync('old');
      Link('${root.path}/alias.txt').createSync('real.txt');
      await files.write(FileText(RelativePath('alias.txt'), 'new'));
      expect(FileSystemEntity.isLinkSync('${root.path}/alias.txt'), isTrue);
      expect(File('${root.path}/real.txt').readAsStringSync(), 'new');
    });
  });

  test(
    'a file it cannot open is refused with why, not as not UTF-8',
    () async {
      final locked = File('${root.path}/locked.txt')..writeAsStringSync('x');
      Process.runSync('chmod', ['000', locked.path]);
      addTearDown(() => Process.runSync('chmod', ['600', locked.path]));
      final why = nothingRan(await files.read(RelativePath('locked.txt')));
      expect(why, startsWith('locked.txt: '));
      expect(why, isNot(contains('UTF-8')));
    },
    // Root can open any file, so there is nothing to refuse.
    skip: uid == 0,
  );

  group('a write that fails after making its folders', () {
    /// Files whose writes fail at the disk, the way a full one does.
    Future<FilesUnderRoot> failingDisk() async => FilesUnderRoot(
      root,
      writeFileBytes: (bytes, writeToFile) async =>
          throw const FileSystemException('No space left on device'),
    );

    test('removes the folders it made, so nothing ran', () async {
      final failing = await failingDisk();
      final why = nothingRan(
        await failing.write(FileText(RelativePath('new/deep/x.txt'), 'x')),
      );
      expect(why, 'new/deep/x.txt: No space left on device');
      expect(root.listSync(), isEmpty);
    });

    test('keeps the folders that were there before', () async {
      Directory('${root.path}/kept').createSync();
      final failing = await failingDisk();
      nothingRan(
        await failing.write(FileText(RelativePath('kept/new/x.txt'), 'x')),
      );
      expect(root.listSync(recursive: true).map((e) => e.path), [
        '${root.path}/kept',
      ]);
    });

    test('leaves a file it would have replaced as it was', () async {
      File('${root.path}/a.txt').writeAsStringSync('old');
      final failing = await failingDisk();
      nothingRan(await failing.write(FileText(RelativePath('a.txt'), 'new')));
      expect(File('${root.path}/a.txt').readAsStringSync(), 'old');
      expect(root.listSync().map((e) => e.path), ['${root.path}/a.txt']);
    });

    test('the folders it makes appear only with the file in them', () async {
      final seen = <String>[];
      final modes = <String>[];
      final watched = FilesUnderRoot(
        root,
        writeFileBytes: (bytes, writeToFile) async {
          for (final e in root.listSync()) {
            seen.add(e.path.split('/').last);
            // Already the group's, so the suit can remove it if the driver
            // dies before it is published.
            modes.add((e.statSync().mode & 0xFFF).toRadixString(8));
          }
          writeToFile(bytes);
        },
      );
      await watched.write(FileText(RelativePath('new/deep/x.txt'), 'x'));
      expect(seen, [startsWith('.file-driver-')]);
      expect(modes, ['2770']);
      expect(File('${root.path}/new/deep/x.txt').readAsStringSync(), 'x');
      expect(root.listSync().map((e) => e.path), ['${root.path}/new']);
    });

    test('a folder someone else makes meanwhile is theirs: the write is '
        'refused and their folder and file kept', () async {
      final racing = FilesUnderRoot(
        root,
        writeFileBytes: (bytes, writeToFile) async {
          File('${root.path}/new/other.txt')
            ..createSync(recursive: true)
            ..writeAsStringSync('theirs');
          writeToFile(bytes);
        },
      );
      expect(
        nothingRan(
          await racing.write(FileText(RelativePath('new/x.txt'), 'x')),
        ),
        startsWith('new/x.txt: '),
      );
      expect(File('${root.path}/new/other.txt').readAsStringSync(), 'theirs');
      expect(File('${root.path}/new/x.txt').existsSync(), isFalse);
      expect(root.listSync().map((e) => e.path), ['${root.path}/new']);
    });

    test(
      'an empty folder someone else makes meanwhile is not replaced',
      () async {
        final racing = FilesUnderRoot(
          root,
          writeFileBytes: (bytes, writeToFile) async {
            Directory('${root.path}/new').createSync();
            writeToFile(bytes);
          },
        );
        nothingRan(
          await racing.write(FileText(RelativePath('new/x.txt'), 'x')),
        );
        expect(Directory('${root.path}/new').listSync(), isEmpty);
        expect(root.listSync().map((e) => e.path), ['${root.path}/new']);
      },
    );
  });

  group('NameInFolder', () {
    test('is one name, spelled as UTF-8 will write it', () {
      for (final bad in [
        '',
        '.',
        '..',
        'a/b',
        '/abs',
        'nul\u0000',
        'lone\uD800',
        '\uDC00',
      ]) {
        expect(NameInFolder.parse(bad), isNull, reason: bad);
      }
      expect(NameInFolder.parse('ok \u{1F600}.txt')?.value, 'ok \u{1F600}.txt');
      expect(NameInFolder.parse('...')?.value, '...');
    });
  });

  group('the identity of an open file', () {
    test('is the same for two opens of one file, and a hard link to it; '
        'different for another file', () {
      File('${root.path}/a').writeAsStringSync('x');
      File('${root.path}/b').writeAsStringSync('x');
      expect(
        Process.runSync('ln', ['${root.path}/a', '${root.path}/hard']).exitCode,
        0,
      );
      final folder = OpenFolder.at(root);
      addTearDown(folder.close);
      final ids = [
        for (final name in ['a', 'a', 'hard', 'b'])
          (() {
            final f = folder.fileBeneath(RelativePath(name), forWriting: false);
            try {
              return f.stat().identity;
            } finally {
              f.close();
            }
          })(),
      ];
      expect(ids[1], ids[0]);
      expect(ids[2], ids[0]);
      expect(ids[3], isNot(ids[0]));
    });
  });

  group('whyNothingCanBeOpened', () {
    test('is null where the kernel opens beneath the root', () {
      expect(files.whyNothingCanBeOpened(), isNull);
    });

    test('names a root that is not there', () {
      expect(
        FilesUnderRoot(Directory('${base.path}/gone')).whyNothingCanBeOpened(),
        '${base.path}/gone: No such file or directory',
      );
    });
  });

  group('answer', () {
    /// The outcome a grant of [request], JSON text, gets, as the outcome
    /// entry's `result` holds it.
    Future<String> raw(String request) async => jsonEncode(
      await outcomeOfGrant(
        files,
        JsonObject.decode(
          '{"proposed":"${'ab' * 32}","suit":"suit-1","request":$request}',
        ),
      ),
    );

    const write = '{"kind":"write","file":{"path":"a","text":"x"}}';

    test('is the outcome as JSON', () async {
      expect(
        await raw('{"kind":"read","path":"a"}'),
        '{"kind":"ran","output":{"kind":"missing"}}',
      );
    });

    test('answers each kind in the bytes 0.6.2 wrote', () async {
      expect(await raw(write), '{"kind":"ran","output":{"replaced":false}}');
      expect(await raw(write), '{"kind":"ran","output":{"replaced":true}}');
      expect(
        await raw('{"kind":"read","path":"a"}'),
        '{"kind":"ran","output":{"kind":"text","text":"x"}}',
      );
      expect(
        await raw('{"kind":"readBytes","path":"a"}'),
        '{"kind":"ran","output":{"kind":"bytes","base64":"eA=="}}',
      );
    });

    test('writes a surrogate pair sent as escapes, byte for byte', () async {
      expect(
        await raw(
          r'{"kind":"write","file":{"path":"e","text":"\uD83D\uDE00"}}',
        ),
        '{"kind":"ran","output":{"replaced":false}}',
      );
      expect(
        File('${root.path}/e').readAsBytesSync(),
        utf8.encode('\u{1F600}'),
      );
    });

    test('refuses what is not a file request, and does nothing', () async {
      // Each with the path its refusal names, where it names one. An unknown
      // key is refused by the object holding it, never by the key itself.
      for (final (request, field) in const [
        ('{"kind":"delete","path":"a"}', '`request.kind`'),
        ('{"kind":"write","path":"a"}', '`request.file`'),
        ('{"kind":"read","path":3}', '`request.path`'),
        ('{"kind":"read","path":"a","extra":1}', '`request` is not limited'),
        ('{"kind":"read","path":"./a"}', '`request.path`'),
        (
          '{"kind":"write","file":{"path":"gone/../a","text":"x"}}',
          '`request.file.path`',
        ),
        (
          '{"kind":"write","file":{"path":"/a","text":"x"}}',
          '`request.file.path`',
        ),
        // What would not reach the disk as written: the file system cuts a
        // name at NUL, and Dart's UTF-8 encoder turns a lone surrogate, in a
        // name or in text, into U+FFFD. A NUL in text is stored as written.
        (r'{"kind":"read","path":"a\u0000b"}', '`request.path`'),
        (
          r'{"kind":"write","file":{"path":"a\uD800","text":"x"}}',
          '`request.file.path`',
        ),
        (
          r'{"kind":"write","file":{"path":"a","text":"x\uDC00"}}',
          '`request.file.text`',
        ),
        (
          r'{"kind":"write","file":{"path":"a","text":"\uD800x"}}',
          '`request.file.text`',
        ),
        ('"not an object"', null),
      ]) {
        final outcome = Outcome<Never>.fromJson(
          JsonValue.parse(jsonDecode(await raw(request))),
          (_) => throw const FormatException('output'),
        );
        final why = nothingRan(outcome);
        expect(why, startsWith('not a grant'));
        expect(why, isNot(contains('extra')), reason: request);
        if (field != null) {
          expect(why, contains(field), reason: request);
        }
      }
      expect(root.listSync(), isEmpty);
    });
  });
}
