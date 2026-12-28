import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_folder_held_open/is_folder_held_open.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';

/// Reads and writes files under one suit's root.
///
/// The driver runs as a user in the suit's group, so a read or write can
/// reach what that group can and no more: that is the wall. Within it, every
/// open starts from a handle on the root and the kernel resolves the path,
/// following links but refusing any that lead above the root, so a path
/// that leaves it, by its text or through a link, is [NothingRan] even when
/// a link is swapped in between. A folder the loop's programs move elsewhere
/// after the driver opened it takes the write with it; it is still a folder
/// they can write, so the write reaches nothing new.
final class FilesUnderRoot implements ReadsAndWritesFiles {
  /// [writeFileBytes] puts a write's bytes in its new file by calling
  /// `writeToFile`, which flushes them to disk.
  FilesUnderRoot(
    this.root, {
    this.maxBytes = defaultMaxBytes,
    Future<void> Function(
      Uint8List bytes,
      void Function(Uint8List bytes) writeToFile,
    )?
    writeFileBytes,
  }) : _writeFileBytes =
           writeFileBytes ?? ((bytes, writeToFile) async => writeToFile(bytes));

  final Directory root;

  /// The most a file may hold to be read, or a text to be written: every
  /// byte is recorded.
  final int maxBytes;

  final Future<void> Function(
    Uint8List bytes,
    void Function(Uint8List bytes) writeToFile,
  )
  _writeFileBytes;

  static const defaultMaxBytes = 8 << 20;

  /// The permission bits of a file a write makes where there was none:
  /// the suit's group can read and write it, whatever the driver's umask.
  static const newFileMode = 0x1B0; // 0660

  /// The permission bits of a folder a write makes: as [newFileMode], and
  /// setgid, so what is made in it takes the suit's group.
  static const newFolderMode = 0x5F8; // 2770

  /// How the name of whatever a write has not yet put in place starts.
  static final _stagedPrefix = NameInFolder.parse(
    '.file-driver-',
  )!; // one name: no `/`, not `.` or `..`

  /// A file only the driver can open until its bytes are all there. If the
  /// driver dies first, the suit can still remove it: unlinking needs only
  /// write access to the folder it is in.
  static const _stagedFileMode = 0x180; // 0600

  /// The permission bits of the file that replaces one with [oldMode]. The
  /// new file is the driver's, so the suit, which owned the old one, now
  /// reaches it through its group: the group gets what the owner had, and
  /// no setuid, setgid or sticky bit, which would make it run as the driver.
  static int modeReplacing(int oldMode) {
    final bits = oldMode & 0x1FF; // rwxrwxrwx
    return bits | ((bits & 0x1C0) >> 3); // owner's rwx onto the group's
  }

  /// Why the driver cannot serve [root] as every read and write needs, or
  /// null when it can: the kernel opens and stats beneath the root, and
  /// refuses a step above it. A system without those calls, a sandbox that
  /// blocks them, or a kernel that ignores the confinement would otherwise
  /// make every action [NothingRan], or not confined, quietly.
  String? whyNothingCanBeOpened() {
    if (!kernelCallsKnownHere) {
      return 'is_file_driver does not know the kernel calls of this system';
    }
    OpenFolder? top;
    OpenFile? again;
    try {
      top = OpenFolder.at(root);
      again = top.fileBeneath(RelativePath.root, forWriting: false);
      if (again.stat().kind != OpenedKind.folder) {
        return '${root.path} is not a folder';
      }
      try {
        top.folderBeneath(RelativePath('..')).close();
        return 'the kernel opened a path above ${root.path}';
      } on LeavesTheFolder {
        return null;
      }
    } on LeavesTheFolder catch (e) {
      return '$e';
    } on FileSystemException catch (e) {
      return '${root.path}: ${e.osError?.message ?? e.message}';
    } on Object catch (e) {
      // OpenFolder.at's UnsupportedError, when the kernel opened `..`. The
      // service has to say why and exit 78, not end on an uncaught error.
      return '$e';
    } finally {
      again?.close();
      top?.close();
    }
  }

  /// The encoded outcome of [request]: what the outcome entry's `result`
  /// holds.
  Future<Object?> answer(FileRequest request) async {
    return switch (request) {
      ReadFileRequest(:final path) => (await read(
        path,
      )).toJson((result) => result.toJson()),
      ReadFileBytesRequest(:final path) => (await readBytes(
        path,
      )).toJson((result) => result.toJson()),
      WriteFileRequest(:final file) => (await write(
        file,
      )).toJson((wrote) => wrote.toJson()),
    };
  }

  /// The file's exact text, line endings and all; [NothingRan] when it is
  /// not UTF-8, never decoded loosely.
  @override
  Future<Outcome<ReadResult>> read(RelativePath path) async =>
      switch (await readBytes(path)) {
        Ran(output: ReadBytes(:final bytes)) => _decode(path, bytes),
        Ran(output: ReadMissing()) => const Ran(ReadMissing()),
        final NothingRan nothing => nothing,
        StoppedPartway(:final why, :final whatWouldFixIt) => StoppedPartway(
          why: why,
          done: null,
          whatWouldFixIt: whatWouldFixIt,
        ),
      };

  /// Keeps a leading byte order mark, which `utf8.decode` drops, so a read
  /// then a write leaves the file as it was.
  static Outcome<ReadResult> _decode(RelativePath path, Uint8List bytes) {
    final bom =
        bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF;
    try {
      final text = utf8.decode(bytes);
      return Ran(
        ReadText.replacingNonInterchangeCharacters(
          bom ? '${String.fromCharCode(0xFEFF)}$text' : text,
        ),
      );
    } on FormatException {
      return NothingRan('$path is not UTF-8 text');
    }
  }

  /// The file's exact bytes; [NothingRan] when it holds more than
  /// [maxBytes] or is not a regular file. A read changes nothing, so every
  /// failure is [NothingRan].
  @override
  Future<Outcome<BytesReadResult>> readBytes(RelativePath path) async {
    OpenFolder? top;
    OpenFile? file;
    try {
      top = OpenFolder.at(root);
      file = top.fileBeneath(path, forWriting: false);
      switch (file.stat().kind) {
        case OpenedKind.folder:
          return NothingRan('$path is a folder');
        case OpenedKind.other:
          return NothingRan('$path is not a regular file');
        case OpenedKind.regularFile:
          // Read one byte past the cap rather than trust a size taken before
          // the read: the file can grow in between.
          final bytes = file.readUpTo(maxBytes + 1);
          if (bytes.length > maxBytes) {
            return NothingRan('$path is larger than $maxBytes bytes');
          }
          return Ran(ReadBytes(bytes));
      }
    } on LeavesTheFolder {
      return NothingRan(_outside(path));
    } on PathNotFoundException {
      return const Ran(ReadMissing());
    } on FileSystemException catch (e) {
      return NothingRan(_failed(path, e));
    } finally {
      file?.close();
      top?.close();
    }
  }

  /// Writes [FileText.text] as UTF-8, creating the folders it is in.
  ///
  /// Into a folder that exists, the text goes to a new file beside the old
  /// one, which is then renamed over it, so a reader sees the whole old file
  /// or the whole new one, never a part. The new file takes the old one's
  /// group and the bits [modeReplacing] gives. A file with no old one gets
  /// [newFileMode] and its folder's group. A link inside the root is
  /// written through rather than replaced; a link to nothing, and a file the
  /// driver cannot write, are [NothingRan].
  ///
  /// The folders it has to make are built, with the file, under a
  /// `.file-driver-*` name, and appear in one rename that never replaces
  /// anything. So a write that fails leaves no folder in the root, and never
  /// removes one anyone else made. If it cannot remove what it built, it is
  /// [StoppedPartway].
  @override
  Future<Outcome<Wrote>> write(FileText file) async {
    final path = file.path;
    if (path.value.isEmpty) return NothingRan('$path is a folder');
    final bytes = utf8.encode(file.text);
    if (bytes.length > maxBytes) {
      return NothingRan('the text for $path is larger than $maxBytes bytes');
    }
    // A normalised path keeps `..` only at its start, where it leaves the
    // root; every other segment is one name.
    final segments = path.value.split('/').map(NameInFolder.parse).toList();
    if (segments.contains(null)) return NothingRan(_outside(path));
    final folders = segments.nonNulls.toList();
    final name = folders.removeLast();

    final opened = <OpenFolder>[];
    // The file the write replaces, or the one a link there leads to.
    OpenFile? old;
    final built = <_Built>[];
    try {
      final top = OpenFolder.at(root);
      opened.add(top);

      // The deepest folder on the path that exists.
      var folder = top;
      var under = '';
      var existing = 0;
      for (final segment in folders) {
        final next = _join(under, segment);
        try {
          folder = top.folderBeneath(RelativePath(next));
        } on PathNotFoundException {
          break;
        }
        opened.add(folder);
        under = next;
        existing++;
      }

      final missing = folders.sublist(existing);
      if (missing.isNotEmpty) {
        // Built under a name no one looks for, with the modes and group it
        // will keep, so the suit can remove it if the driver dies before
        // publishing. The group is the folder's, as setgid would give it,
        // even where the loop's programs cleared setgid.
        final group = folder.group;
        final unpublished = NameInFolder.staged(_stagedPrefix);
        folder.makeFolderHere(unpublished, newFolderMode);
        var shown = _join(under, unpublished);
        built.add((
          inFolder: folder,
          name: unpublished,
          isFolder: true,
          shown: shown,
        ));
        var inside = folder.folderHere(unpublished);
        opened.add(inside);
        inside.setGroup(group);
        inside.setMode(newFolderMode);
        for (final segment in missing.skip(1)) {
          inside.makeFolderHere(segment, newFolderMode);
          shown = _join(shown, segment);
          built.add((
            inFolder: inside,
            name: segment,
            isFolder: true,
            shown: shown,
          ));
          inside = inside.folderHere(segment);
          opened.add(inside);
          inside.setGroup(group);
          inside.setMode(newFolderMode);
        }
        await _stage(inside, name, newFileMode, group, bytes, built, shown);
        folder.publishHere(unpublished, missing.first);
        built.clear();
        return const Ran(Wrote(replaced: false));
      }

      // Where the bytes go: the name itself, or where a link there leads.
      var into = folder;
      var intoUnder = under;
      var target = name;
      if (folder.isLinkHere(name)) {
        final linked = _join(under, name);
        final OpenFile through;
        try {
          through = top.fileBeneath(RelativePath(linked), forWriting: true);
        } on PathNotFoundException {
          throw _Refused('$path is a link to nothing');
        }
        old = through;
        final real = switch (top.whereBeneath(through)) {
          Beneath(:final path) => path.value,
          // It opened beneath the root, but its name there no longer opens
          // to it: moved or removed since, or the check itself could not
          // open it, as macOS can't a file it may write but not read.
          NotBeneath() => throw _Refused(
            '$path is a link to a file that could not be found again under '
            'the root',
          ),
          UnderANameNoPathHolds() => throw _Refused(
            '$path is a link to a file whose name can\'t be recorded',
          ),
        };
        final slash = real.lastIndexOf('/');
        final realName =
            NameInFolder.parse(real.substring(slash + 1)) ??
            (throw LeavesTheFolder(linked));
        intoUnder = slash < 0 ? '' : real.substring(0, slash);
        into = top.folderBeneath(RelativePath(intoUnder));
        opened.add(into);
        target = realName;
        // The name was right when it was read: the file there now must still
        // be the one the link led to, not one swapped in since.
        final OpenFile there;
        try {
          there = into.fileHere(target, forWriting: true);
        } on PathNotFoundException {
          throw _Refused('$path is a link to a file that was removed');
        }
        try {
          if (there.stat().identity != through.stat().identity) {
            throw _Refused('$path is a link whose file changed meanwhile');
          }
        } finally {
          there.close();
        }
      } else {
        // Opening to write changes nothing, never creates, and fails as the
        // write would on a file the suit cannot write.
        try {
          old = folder.fileHere(name, forWriting: true);
        } on PathNotFoundException {
          old = null;
        }
      }

      // A replaced file's mode and group, or null for a new file, which
      // takes its folder's group.
      ({int mode, int group})? replacing;
      if (old case final existing?) {
        final stat = existing.stat();
        switch (stat.kind) {
          case OpenedKind.folder:
            throw _Refused('$path is a folder');
          case OpenedKind.other:
            throw _Refused('$path is not a regular file');
          case OpenedKind.regularFile:
            replacing = (mode: modeReplacing(stat.mode), group: stat.group);
        }
      }

      final staged = NameInFolder.staged(_stagedPrefix);
      await _stage(
        into,
        staged,
        replacing?.mode ?? newFileMode,
        replacing?.group ?? into.group,
        bytes,
        built,
        intoUnder,
      );
      into.renameHere(staged, target);
      built.clear();
      return Ran(Wrote(replaced: replacing != null));
    } on _Refused catch (e) {
      return _undo(e.why, built);
    } on LeavesTheFolder {
      return _undo(_outside(path), built);
    } on FileSystemException catch (e) {
      final why = e.osError?.errorCode == _isAFolder
          ? '$path is a folder'
          : _failed(path, e);
      return _undo(why, built);
    } finally {
      old?.close();
      for (final folder in opened) {
        folder.close();
      }
    }
  }

  /// A new file [name] in [into], holding [bytes], with group [group] and
  /// permission bits [mode] once they are all there; recorded in [built] as
  /// soon as it exists. [under] is [into]'s path under the root.
  Future<void> _stage(
    OpenFolder into,
    NameInFolder name,
    int mode,
    int group,
    Uint8List bytes,
    List<_Built> built,
    String under,
  ) async {
    final file = into.createFileHere(name, _stagedFileMode);
    built.add((
      inFolder: into,
      name: name,
      isFolder: false,
      shown: _join(under, name),
    ));
    try {
      await _writeFileBytes(bytes, file.writeAll);
      // The group before the mode, since a change of group can clear bits.
      file.setGroup(group);
      file.setMode(mode);
    } finally {
      file.close();
    }
  }

  /// Removes what a failed write built, deepest first; [StoppedPartway]
  /// naming what it could not remove.
  static Outcome<Wrote> _undo(String why, List<_Built> built) {
    final left = <String>[];
    for (final (:inFolder, :name, :isFolder, :shown) in built.reversed) {
      try {
        isFolder
            ? inFolder.removeFolderHere(name)
            : inFolder.removeFileHere(name);
      } on PathNotFoundException {
        // Gone already, so nothing is left.
      } on FileSystemException catch (e) {
        stderr.writeln('is_file_driver: could not remove $shown: $e');
        left.add(shown);
      }
    }
    if (left.isEmpty) return NothingRan(why);
    return StoppedPartway(
      why: '$why; it left behind ${left.join(', ')}, which it could not remove',
      done: null,
    );
  }

  static String _join(String under, NameInFolder name) =>
      under.isEmpty ? '$name' : '$under/$name';

  static const _isAFolder = 21; // EISDIR, the same on Linux and macOS

  static String _outside(RelativePath path) => '$path is outside the root';

  static String _failed(RelativePath path, FileSystemException e) =>
      '$path: ${e.osError?.message ?? e.message}';
}

/// Something a write made and has not yet put in place: the folder it is
/// in, its name there, whether it is a folder, and its path under the root.
typedef _Built = ({
  OpenFolder inFolder,
  NameInFolder name,
  bool isFolder,
  String shown,
});

/// A write the driver will not make, for [why].
final class _Refused implements Exception {
  const _Refused(this.why);

  final String why;
}
