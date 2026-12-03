import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_path_confinement/is_path_confinement.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';

import 'chmod.dart';

/// Reads and writes files under one suit's root.
///
/// The driver runs as a user in the suit's group, so a read or write can
/// reach what that group can and no more: that is the wall. A path that
/// leaves the root, by its text or through a symlink, is also [NothingRan] at
/// the moment of reading or writing, but that guards against mistakes only,
/// since a link can be swapped between the check and the open.
final class FilesUnderRoot implements ReadsAndWritesFiles {
  /// [writeFileBytes] puts a write's bytes in its new file, flushed to disk
  /// by default.
  FilesUnderRoot(
    this.root, {
    this.maxBytes = defaultMaxBytes,
    Future<void> Function(File file, List<int> bytes)? writeFileBytes,
  }) : _writeFileBytes =
           writeFileBytes ??
           ((file, bytes) => file.writeAsBytes(bytes, flush: true));

  final Directory root;

  /// The most a file may hold to be read, or a text to be written: every
  /// byte is recorded.
  final int maxBytes;

  final Future<void> Function(File file, List<int> bytes) _writeFileBytes;

  static const defaultMaxBytes = 8 << 20;

  /// The encoded outcome of [request], a [FileRequest] as JSON: what the
  /// outcome entry's `result` holds. A request that doesn't decode is
  /// [NothingRan], naming the field.
  Future<Object?> answer(Object? request) async {
    final FileRequest decoded;
    try {
      decoded = FileRequest.fromJson(request);
    } on FormatException catch (e) {
      return encodeOutcome<Never>(
        NothingRan('not a file request: ${e.message}'),
        (output) => output,
      );
    }
    return switch (decoded) {
      ReadFileRequest(:final path) => encodeOutcome(
        await read(path),
        (result) => result.toJson(),
      ),
      ReadFileBytesRequest(:final path) => encodeOutcome(
        await readBytes(path),
        (result) => result.toJson(),
      ),
      WriteFileRequest(:final file) => encodeOutcome(
        await write(file),
        (wrote) => wrote.toJson(),
      ),
    };
  }

  /// The file's exact text, line endings and all; [NothingRan] when it is
  /// not UTF-8, never decoded loosely.
  @override
  Future<Outcome<ReadResult>> read(RelativePath path) async =>
      switch (await readBytes(path)) {
        Ran(output: ReadBytes(:final bytes)) => _decode(path, bytes),
        Ran(output: ReadMissing()) => const Ran(ReadMissing()),
        NothingRan(:final why) => NothingRan(why),
        StoppedPartway(:final why) => StoppedPartway(why: why, done: null),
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
      return Ran(ReadText(bom ? '${String.fromCharCode(0xFEFF)}$text' : text));
    } on FormatException {
      return NothingRan('$path is not UTF-8 text');
    }
  }

  /// The file's exact bytes; [NothingRan] when it holds more than
  /// [maxBytes]. A read changes nothing, so every failure is [NothingRan].
  @override
  Future<Outcome<BytesReadResult>> readBytes(RelativePath path) async {
    final file = _resolve(path);
    if (file == null) return NothingRan(_outside(path));
    if (_isFolder(file)) return NothingRan('$path is a folder');
    try {
      final opened = await file.open();
      try {
        // Read one byte past the cap rather than trust a size taken before
        // the read: the file can grow in between.
        final bytes = BytesBuilder(copy: false);
        while (bytes.length <= maxBytes) {
          final chunk = await opened.read(maxBytes + 1 - bytes.length);
          if (chunk.isEmpty) break;
          bytes.add(chunk);
        }
        if (bytes.length > maxBytes) {
          return NothingRan('$path is larger than $maxBytes bytes');
        }
        return Ran(ReadBytes(bytes.takeBytes()));
      } finally {
        await opened.close();
      }
    } on PathNotFoundException {
      return const Ran(ReadMissing());
    } on FileSystemException catch (e) {
      return NothingRan(_failed(path, e));
    }
  }

  /// Writes [FileText.text] as UTF-8, creating the folders it is in.
  ///
  /// The text goes to a new file beside the old one, which is then renamed
  /// over it, so a reader sees the whole old file or the whole new one,
  /// never a part. The new file takes the old one's read, write and execute
  /// bits, never setuid, setgid or sticky: the new file is the driver's, and
  /// a setuid bit would make it run as the driver. A link inside the root is
  /// written through rather than replaced, and a file the driver cannot
  /// write is [NothingRan].
  ///
  /// A write that fails removes the folders it made, so it can answer
  /// [NothingRan]; one it could not remove makes it [StoppedPartway].
  @override
  Future<Outcome<Wrote>> write(FileText file) async {
    final path = file.path;
    final resolved = _resolve(path);
    if (resolved == null) return NothingRan(_outside(path));
    if (_isFolder(resolved)) return NothingRan('$path is a folder');
    final bytes = utf8.encode(file.text);
    if (bytes.length > maxBytes) {
      return NothingRan('the text for $path is larger than $maxBytes bytes');
    }
    var made = const <Directory>[];
    Directory? scratch;
    try {
      final replaced = await resolved.exists();
      final target = replaced
          ? File(await resolved.resolveSymbolicLinks())
          : resolved;
      int? mode;
      if (replaced) {
        // Opening to append changes nothing, and fails as the write would
        // have on a file the suit cannot write.
        await (await target.open(mode: FileMode.append)).close();
        mode = (await target.stat()).mode & 0x1FF;
      }
      made = await _missingFolders(target.parent);
      await target.parent.create(recursive: true);
      // A folder of its own, made with a name no other file has, beside the
      // target so the rename stays on one filesystem.
      scratch = await target.parent.createTemp('.file-driver-');
      final next = File('${scratch.path}/next');
      await _writeFileBytes(next, bytes);
      if (mode != null && !chmod(next.path, mode)) {
        throw FileSystemException('could not keep its permissions');
      }
      await next.rename(target.path);
      await _removeScratch(scratch);
      return Ran(Wrote(replaced: replaced));
    } on FileSystemException catch (e) {
      final left = [
        if (!await _removeScratch(scratch)) scratch!,
        ...await _removeEmpty(made),
      ];
      final why = _failed(path, e);
      if (left.isEmpty) return NothingRan(why);
      final shown = left.map((folder) => _shown(folder)).join(', ');
      return StoppedPartway(
        why: '$why; it left behind $shown, which it could not remove',
        done: null,
      );
    }
  }

  /// [folder] and each folder above it that doesn't exist yet, deepest
  /// first: the ones creating [folder] will make.
  static Future<List<Directory>> _missingFolders(Directory folder) async {
    final missing = <Directory>[];
    for (var d = folder; !await d.exists(); d = d.parent) {
      missing.add(d);
    }
    return missing;
  }

  /// Removes each of [folders], deepest first, only while it is empty, so
  /// nothing another write put there goes; the ones still there.
  static Future<List<Directory>> _removeEmpty(List<Directory> folders) async {
    final left = <Directory>[];
    for (final folder in folders) {
      try {
        await folder.delete();
      } on PathNotFoundException {
        // Never made, so nothing is left.
      } on FileSystemException {
        left.add(folder);
      }
    }
    return left;
  }

  /// Removes a write's [scratch] folder and what is in it; false when it
  /// is still there.
  static Future<bool> _removeScratch(Directory? scratch) async {
    if (scratch == null) return true;
    try {
      await scratch.delete(recursive: true);
      return true;
    } on FileSystemException catch (e) {
      stderr.writeln(
        'is_file_driver: could not remove ${scratch.path}: '
        '${e.osError?.message ?? e.message}',
      );
      return false;
    }
  }

  /// [folder]'s path under [root], or its whole path when it isn't there.
  String _shown(Directory folder) {
    final prefix = '${root.absolute.path}/';
    return folder.path.startsWith(prefix)
        ? folder.path.substring(prefix.length)
        : folder.path;
  }

  /// [path] under [root], or null when it resolves outside it. Both sides
  /// are resolved to real paths, so a symlink that leads out is outside.
  File? _resolve(RelativePath path) {
    final joined = path.value.isEmpty
        ? root.absolute.path
        : '${root.absolute.path}/${path.value}';
    return isInsideTree(root, joined) ? File(joined) : null;
  }

  static bool _isFolder(File file) =>
      FileSystemEntity.typeSync(file.path) == FileSystemEntityType.directory;

  static String _outside(RelativePath path) => '$path is outside the root';

  static String _failed(RelativePath path, FileSystemException e) =>
      '$path: ${e.osError?.message ?? e.message}';
}
