import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';

/// An open beneath a folder that resolved above it, by `..` or through a
/// link: the kernel refused it.
final class LeavesTheFolder implements Exception {
  const LeavesTheFolder(this.path);

  final String path;

  @override
  String toString() => '$path leaves the folder it was opened beneath';
}

/// What an opened descriptor is.
enum OpenedKind { folder, regularFile, other }

/// The device and inode of a file: the same for every name and open of it.
typedef FileIdentity = ({int device, int inode});

/// Whether this system is one the driver knows the kernel calls of.
bool get kernelCallsKnownHere => _flagsHere != null;

/// One name in a folder: never empty, `.` or `..`, and with no `/`, NUL or
/// lone surrogate, so an operation given it touches that folder's entry,
/// spelled as written, and nothing else.
final class NameInFolder {
  const NameInFolder._(this.value);

  /// [raw] as one name in a folder, or null when it is not one.
  static NameInFolder? parse(String raw) =>
      raw.isEmpty ||
          raw == '.' || // wire-ok: path syntax, "this folder"
          raw == '..' || // wire-ok: path syntax, "go up a level"
          raw.contains('/') ||
          raw.contains('\u0000') ||
          _hasLoneSurrogate(raw)
      ? null
      : NameInFolder._(raw);

  /// Whether UTF-8 encoding would replace part of [raw] with U+FFFD.
  static bool _hasLoneSurrogate(String raw) {
    for (var i = 0; i < raw.length; i++) {
      final unit = raw.codeUnitAt(i);
      if (unit >= 0xDC00 && unit <= 0xDFFF) return true;
      if (unit >= 0xD800 && unit <= 0xDBFF) {
        if (i + 1 == raw.length) return true;
        final next = raw.codeUnitAt(i + 1);
        if (next < 0xDC00 || next > 0xDFFF) return true;
        i++;
      }
    }
    return false;
  }

  /// A name no other entry is likely to have, for something this process
  /// makes and later renames or removes.
  static NameInFolder staged() => NameInFolder._(
    '.file-driver-${_names.nextInt(1 << 32).toRadixString(16)}',
  );

  static final _names = Random.secure();

  final String value;

  @override
  String toString() => value;
}

/// Where an open file really is, seen from an [OpenFolder].
sealed class WhereBeneath {
  const WhereBeneath();
}

/// Beneath the folder, at [path].
final class Beneath extends WhereBeneath {
  const Beneath(this.path);

  final RelativePath path;
}

/// Not beneath the folder.
final class NotBeneath extends WhereBeneath {
  const NotBeneath();
}

/// Under a name no [RelativePath] holds, so it could not be recorded: one
/// with a noncharacter, or one that isn't UTF-8, which can't be read far
/// enough to say whether it is beneath the folder.
final class UnderANameNoPathHolds extends WhereBeneath {
  const UnderANameNoPathHolds();
}

/// A folder this process holds open. Paths opened from it are resolved by
/// the kernel, which follows links but refuses any step above the folder, so
/// no link swapped in between a check and an open can lead out.
final class OpenFolder {
  OpenFolder._(this._descriptor);

  /// The folder [folder], following links on the way to it.
  factory OpenFolder.at(Directory folder) {
    final absolute = folder.absolute.path;
    return OpenFolder._(
      _withNative(absolute, (p) {
        final fd = _openat(
          _atCurrentFolder,
          p,
          _flags.directory | _flags.closeOnExec,
          0,
        );
        final errno = _errnoAfter(fd);
        return fd >= 0 ? fd : _throw(errno, 'open', absolute);
      }),
    );
  }

  final int _descriptor;

  /// [path] beneath this folder, links followed, as a folder; the empty path
  /// is this folder again.
  OpenFolder folderBeneath(RelativePath path) =>
      OpenFolder._(_openBeneath(path, _flags.directory | _flags.nonBlocking));

  /// The folder [name] directly in this folder, never through a link.
  OpenFolder folderHere(NameInFolder name) => OpenFolder._(
    _openHere(name, _flags.directory | _flags.nonBlocking | _flags.noFollow, 0),
  );

  /// [path] beneath this folder, links followed. For writing, the open never
  /// creates a file and fails as a write would on one this process cannot
  /// write. A named pipe opens without waiting for its other end.
  OpenFile fileBeneath(RelativePath path, {required bool forWriting}) =>
      OpenFile._(
        _openBeneath(
          path,
          (forWriting ? _writeOnly : _readOnly) | _flags.nonBlocking,
        ),
      );

  /// [name], directly in this folder, never through a link: a link there is
  /// an error.
  OpenFile fileHere(NameInFolder name, {required bool forWriting}) =>
      OpenFile._(
        _openHere(
          name,
          (forWriting ? _writeOnly : _readOnly) |
              _flags.nonBlocking |
              _flags.noFollow,
          0,
        ),
      );

  /// A new file named [name] in this folder with permission bits [mode];
  /// an error when anything, a link included, already has that name.
  OpenFile createFileHere(NameInFolder name, int mode) => OpenFile._(
    _openHere(
      name,
      _writeOnly | _flags.create | _flags.exclusive | _flags.noFollow,
      mode,
    ),
  );

  /// Whether [name] in this folder is a symbolic link.
  bool isLinkHere(NameInFolder name) => _withNative(name.value, (p) {
    final buffer = malloc<ffi.Uint8>(1);
    try {
      final n = _readlinkat(_descriptor, p, buffer, 1);
      final errno = _errnoAfter(n);
      if (n >= 0) return true;
      // Not a link, or nothing there at all.
      if (errno == _invalidArgument || errno == _noSuchFile) return false;
      _throw(errno, 'readlink', name.value);
    } finally {
      malloc.free(buffer);
    }
  });

  /// Makes a new folder named [name] in this folder; an error when anything
  /// already has that name.
  void makeFolderHere(NameInFolder name, int mode) =>
      _withNative(name.value, (p) {
        final result = _mkdirat(_descriptor, p, mode);
        final errno = _errnoAfter(result);
        if (result != 0) _throw(errno, 'mkdir', name.value);
      });

  /// Removes the empty folder [name] in this folder.
  void removeFolderHere(NameInFolder name) => _withNative(name.value, (p) {
    final result = _unlinkat(_descriptor, p, _flags.removeFolder);
    final errno = _errnoAfter(result);
    if (result != 0) _throw(errno, 'rmdir', name.value);
  });

  /// Removes the file [name] in this folder.
  void removeFileHere(NameInFolder name) => _withNative(name.value, (p) {
    final result = _unlinkat(_descriptor, p, 0);
    final errno = _errnoAfter(result);
    if (result != 0) _throw(errno, 'unlink', name.value);
  });

  /// Renames [from] to [to], both in this folder, replacing what [to] was.
  void renameHere(NameInFolder from, NameInFolder to) => _rename(from, to, 0);

  /// Renames [from] to [to], both in this folder; an error when anything
  /// already has the name [to], which is left as it was.
  void publishHere(NameInFolder from, NameInFolder to) =>
      _rename(from, to, _noReplace);

  void _rename(NameInFolder from, NameInFolder to, int flags) => _withNative(
    from.value,
    (f) => _withNative(to.value, (t) {
      final result = flags == 0
          ? _renameat(_descriptor, f, _descriptor, t)
          : _renameNoReplace(_descriptor, f, _descriptor, t, flags);
      final errno = _errnoAfter(result);
      if (result != 0) _throw(errno, 'rename', to.value);
    }),
  );

  /// Where [file] really is, seen from this folder, links resolved.
  WhereBeneath whereBeneath(OpenFile file) {
    final folder = '${_realPath(_descriptor)}/';
    final String real;
    try {
      real = _realPath(file._descriptor);
    } on FormatException {
      return const UnderANameNoPathHolds();
    }
    if (!real.startsWith(folder)) return const NotBeneath();
    return switch (RelativePath.parse(real.substring(folder.length))) {
      final path? => Beneath(path),
      null => const UnderANameNoPathHolds(),
    };
  }

  /// This folder's group.
  int get group => _statOf(_descriptor).group;

  void setMode(int mode) => _setMode(_descriptor, mode);

  void setGroup(int group) => _setGroup(_descriptor, group);

  void close() => _close(_descriptor);

  int _openBeneath(RelativePath path, int flags) =>
      _withNative(path.value.isEmpty ? '.' : path.value, (p) {
        // Linux refuses with EAGAIN when a rename elsewhere races a `..`
        // step; a fresh try sees the settled tree.
        for (var attempt = 0; ; attempt++) {
          final (:fd, :errno) = _openUnder(
            _descriptor,
            p,
            flags | _flags.closeOnExec,
          );
          if (fd >= 0) return fd;
          if (errno == _flags.leavesTheFolder) {
            throw LeavesTheFolder(path.value);
          }
          if (errno == _flags.tryAgain && attempt < 8) continue;
          _throw(errno, 'open', path.value);
        }
      });

  int _openHere(NameInFolder name, int flags, int mode) =>
      _withNative(name.value, (p) {
        final fd = _openat(_descriptor, p, flags | _flags.closeOnExec, mode);
        final errno = _errnoAfter(fd);
        return fd >= 0 ? fd : _throw(errno, 'open', name.value);
      });
}

/// A file this process holds open.
final class OpenFile {
  OpenFile._(this._descriptor);

  final int _descriptor;

  /// What this is, its permission bits, its group, and which file it is:
  /// two opens with the same [FileIdentity] are the same file.
  ({OpenedKind kind, int mode, int group, FileIdentity identity}) stat() {
    final (:mode, :group, :identity) = _statOf(_descriptor);
    return (
      kind: switch (mode & _typeMask) {
        _folderType => OpenedKind.folder,
        _regularType => OpenedKind.regularFile,
        _ => OpenedKind.other,
      },
      mode: mode & 0xFFF,
      group: group,
      identity: identity,
    );
  }

  /// Every byte from here to the end, or the first [limit] when there are
  /// more.
  Uint8List readUpTo(int limit) {
    final buffer = malloc<ffi.Uint8>(limit == 0 ? 1 : limit);
    try {
      var filled = 0;
      while (filled < limit) {
        final n = _read(_descriptor, buffer + filled, limit - filled);
        final errno = _errnoAfter(n);
        if (n == 0) break;
        if (n > 0) {
          filled += n;
        } else if (errno != _interrupted) {
          _throw(errno, 'read', '');
        }
      }
      return Uint8List.fromList(buffer.asTypedList(filled));
    } finally {
      malloc.free(buffer);
    }
  }

  /// Writes all of [bytes] and flushes them to the disk.
  void writeAll(List<int> bytes) {
    final buffer = malloc<ffi.Uint8>(bytes.isEmpty ? 1 : bytes.length);
    try {
      buffer.asTypedList(bytes.length).setAll(0, bytes);
      var written = 0;
      while (written < bytes.length) {
        final n = _write(_descriptor, buffer + written, bytes.length - written);
        final errno = _errnoAfter(n);
        if (n >= 0) {
          written += n;
        } else if (errno != _interrupted) {
          _throw(errno, 'write', '');
        }
      }
    } finally {
      malloc.free(buffer);
    }
    final result = _fsync(_descriptor);
    final errno = _errnoAfter(result);
    if (result != 0) _throw(errno, 'fsync', '');
  }

  void setMode(int mode) => _setMode(_descriptor, mode);

  void setGroup(int group) => _setGroup(_descriptor, group);

  void close() => _close(_descriptor);
}

const _readOnly = 0;
const _writeOnly = 1;
const _noSuchFile = 2;
const _interrupted = 4;
const _nameTooLong = 36; // ENAMETOOLONG on Linux, the only caller
const _invalidArgument = 22;
const _typeMask = 0xF000;
const _folderType = 0x4000;
const _regularType = 0x8000;

/// The values this kernel gives the flags and errors that differ by system.
typedef _Flags = ({
  int nonBlocking,
  int create,
  int exclusive,
  int directory,
  int noFollow,
  int closeOnExec,
  int removeFolder,
  int leavesTheFolder,
  int tryAgain,
  int atCurrentFolder,
});

_Flags get _flags =>
    _flagsHere ??
    (throw UnsupportedError(
      'is_file_driver does not run on ${ffi.Abi.current()}',
    ));

/// From each system's headers; null on a system the driver does not know.
final _Flags? _flagsHere = switch (ffi.Abi.current()) {
  ffi.Abi.linuxX64 => _linux(directory: 0x10000, noFollow: 0x20000),
  ffi.Abi.linuxArm64 => _linux(directory: 0x4000, noFollow: 0x8000),
  ffi.Abi.macosArm64 || ffi.Abi.macosX64 => (
    nonBlocking: 0x4,
    create: 0x200,
    exclusive: 0x800,
    directory: 0x100000,
    noFollow: 0x100,
    closeOnExec: 0x1000000,
    removeFolder: 0x80,
    leavesTheFolder: 107, // ENOTCAPABLE
    tryAgain: 35,
    atCurrentFolder: -2,
  ),
  _ => null,
};

_Flags _linux({required int directory, required int noFollow}) => (
  nonBlocking: 0x800,
  create: 0x40,
  exclusive: 0x80,
  directory: directory,
  noFollow: noFollow,
  closeOnExec: 0x80000,
  removeFolder: 0x200,
  leavesTheFolder: 18, // EXDEV
  tryAgain: 11,
  atCurrentFolder: -100,
);

final int _atCurrentFolder = _flags.atCurrentFolder;

final bool _isLinux = Platform.isLinux;

final ffi.DynamicLibrary _libc = ffi.DynamicLibrary.process();

/// The calling thread's errno after a call that returned [result]. Each
/// call that sets it is a leaf call, which never stops for the runtime, and
/// this runs in the next statement, before anything allocates, so no
/// collection can run in between and change it.
int _errnoAfter(int result) => result < 0 ? _errno().value : 0;

final ffi.Pointer<ffi.Int32> Function() _errno = _libc
    .lookupFunction<
      ffi.Pointer<ffi.Int32> Function(),
      ffi.Pointer<ffi.Int32> Function()
    >(_isLinux ? '__errno_location' : '__error', isLeaf: true);

final int Function(int, ffi.Pointer<Utf8>, int, int) _openat = _libc
    .lookupFunction<
      ffi.Int Function(
        ffi.Int,
        ffi.Pointer<Utf8>,
        ffi.Int,
        ffi.VarArgs<(ffi.UnsignedInt,)>,
      ),
      int Function(int, ffi.Pointer<Utf8>, int, int)
    >('openat', isLeaf: true);

/// Opens [path] beneath [folder]: Darwin's `O_RESOLVE_BENEATH`, or Linux's
/// `openat2` with `RESOLVE_BENEATH`, which glibc has no wrapper for. The
/// errno is read before anything else runs.
final ({int fd, int errno}) Function(
  int folder,
  ffi.Pointer<Utf8> path,
  int flags,
)
_openUnder = _isLinux ? _openat2 : _openatBeneath;

({int fd, int errno}) _openatBeneath(
  int folder,
  ffi.Pointer<Utf8> path,
  int flags,
) {
  final fd = _openat(folder, path, flags | 0x1000, 0);
  final errno = _errnoAfter(fd);
  return (fd: fd, errno: errno);
}

({int fd, int errno}) _openat2(int folder, ffi.Pointer<Utf8> path, int flags) {
  // struct open_how { u64 flags; u64 mode; u64 resolve; }
  final how = calloc<ffi.Uint64>(3);
  try {
    how[0] = flags;
    // RESOLVE_NO_MAGICLINKS | RESOLVE_BENEATH
    how[2] = 0x02 | 0x08;
    final fd = _syscall(437, folder, path, how, 24);
    final errno = _errnoAfter(fd);
    return (fd: fd, errno: errno);
  } finally {
    calloc.free(how);
  }
}

final int Function(int, int, ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint64>, int)
_syscall = _libc
    .lookupFunction<
      ffi.Long Function(
        ffi.Long,
        ffi.VarArgs<
          (ffi.Long, ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint64>, ffi.Long)
        >,
      ),
      int Function(int, int, ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint64>, int)
    >('syscall', isLeaf: true);

final int Function(int, ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>, int)
_readlinkat = _libc
    .lookupFunction<
      ffi.Long Function(
        ffi.Int,
        ffi.Pointer<Utf8>,
        ffi.Pointer<ffi.Uint8>,
        ffi.Size,
      ),
      int Function(int, ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>, int)
    >('readlinkat', isLeaf: true);

// mode_t is 32 bits on Linux and 16 on macOS, where a mode, which fits in
// 16, passed as 32 reads the same.
final int Function(int, ffi.Pointer<Utf8>, int) _mkdirat = _libc
    .lookupFunction<
      ffi.Int Function(ffi.Int, ffi.Pointer<Utf8>, ffi.Uint32),
      int Function(int, ffi.Pointer<Utf8>, int)
    >('mkdirat', isLeaf: true);

final int Function(int, ffi.Pointer<Utf8>, int) _unlinkat = _libc
    .lookupFunction<
      ffi.Int Function(ffi.Int, ffi.Pointer<Utf8>, ffi.Int),
      int Function(int, ffi.Pointer<Utf8>, int)
    >('unlinkat', isLeaf: true);

final int Function(int, ffi.Pointer<Utf8>, int, ffi.Pointer<Utf8>) _renameat =
    _libc.lookupFunction<
      ffi.Int Function(ffi.Int, ffi.Pointer<Utf8>, ffi.Int, ffi.Pointer<Utf8>),
      int Function(int, ffi.Pointer<Utf8>, int, ffi.Pointer<Utf8>)
    >('renameat', isLeaf: true);

/// A rename that fails rather than replace what has the new name: Linux's
/// `renameat2` with `RENAME_NOREPLACE`, Darwin's `renameatx_np` with
/// `RENAME_EXCL`.
final int Function(int, ffi.Pointer<Utf8>, int, ffi.Pointer<Utf8>, int)
_renameNoReplace = _libc
    .lookupFunction<
      ffi.Int Function(
        ffi.Int,
        ffi.Pointer<Utf8>,
        ffi.Int,
        ffi.Pointer<Utf8>,
        ffi.UnsignedInt,
      ),
      int Function(int, ffi.Pointer<Utf8>, int, ffi.Pointer<Utf8>, int)
    >(_isLinux ? 'renameat2' : 'renameatx_np', isLeaf: true);

final int _noReplace = _isLinux ? 0x1 : 0x4;

final int Function(int, ffi.Pointer<ffi.Uint8>, int) _read = _libc
    .lookupFunction<
      ffi.Long Function(ffi.Int, ffi.Pointer<ffi.Uint8>, ffi.Size),
      int Function(int, ffi.Pointer<ffi.Uint8>, int)
    >('read', isLeaf: true);

final int Function(int, ffi.Pointer<ffi.Uint8>, int) _write = _libc
    .lookupFunction<
      ffi.Long Function(ffi.Int, ffi.Pointer<ffi.Uint8>, ffi.Size),
      int Function(int, ffi.Pointer<ffi.Uint8>, int)
    >('write', isLeaf: true);

final int Function(int) _fsync = _libc
    .lookupFunction<ffi.Int Function(ffi.Int), int Function(int)>(
      'fsync',
      isLeaf: true,
    );

final int Function(int) _closeNative = _libc
    .lookupFunction<ffi.Int Function(ffi.Int), int Function(int)>(
      'close',
      isLeaf: true,
    );

final int Function(int, int) _fchmod = _libc
    .lookupFunction<
      ffi.Int Function(ffi.Int, ffi.Uint32),
      int Function(int, int)
    >('fchmod', isLeaf: true);

final int Function(int, int, int) _fchown = _libc
    .lookupFunction<
      ffi.Int Function(ffi.Int, ffi.Uint32, ffi.Uint32),
      int Function(int, int, int)
    >('fchown', isLeaf: true);

final ffi.Pointer<Utf8> Function(int) _strerror = _libc
    .lookupFunction<
      ffi.Pointer<Utf8> Function(ffi.Int),
      ffi.Pointer<Utf8> Function(int)
    >('strerror', isLeaf: true);

/// `statx`, whose layout is the same on every Linux architecture, unlike
/// `struct stat`.
final int Function(int, ffi.Pointer<Utf8>, int, int, ffi.Pointer<ffi.Uint8>)
_statx = _libc
    .lookupFunction<
      ffi.Int Function(
        ffi.Int,
        ffi.Pointer<Utf8>,
        ffi.Int,
        ffi.UnsignedInt,
        ffi.Pointer<ffi.Uint8>,
      ),
      int Function(int, ffi.Pointer<Utf8>, int, int, ffi.Pointer<ffi.Uint8>)
    >('statx', isLeaf: true);

/// Darwin's `fstat`; on Intel the 64-bit-inode layout has its own name.
final int Function(int, ffi.Pointer<ffi.Uint8>) _fstat = _libc
    .lookupFunction<
      ffi.Int Function(ffi.Int, ffi.Pointer<ffi.Uint8>),
      int Function(int, ffi.Pointer<ffi.Uint8>)
    >(
      ffi.Abi.current() == ffi.Abi.macosX64 ? r'fstat$INODE64' : 'fstat',
      isLeaf: true,
    );

final int Function(int, int, ffi.Pointer<ffi.Uint8>) _fcntlPath = _libc
    .lookupFunction<
      ffi.Int Function(
        ffi.Int,
        ffi.Int,
        ffi.VarArgs<(ffi.Pointer<ffi.Uint8>,)>,
      ),
      int Function(int, int, ffi.Pointer<ffi.Uint8>)
    >('fcntl', isLeaf: true);

final int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>, int) _readlink =
    _libc.lookupFunction<
      ffi.Long Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>, ffi.Size),
      int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>, int)
    >('readlink', isLeaf: true);

/// The descriptor's file type and permission bits, its group, and its
/// identity.
({int mode, int group, FileIdentity identity}) _statOf(int descriptor) {
  final buffer = calloc<ffi.Uint8>(256);
  final empty = ''.toNativeUtf8();
  try {
    if (_isLinux) {
      // AT_EMPTY_PATH: the descriptor itself. STATX_TYPE | STATX_MODE |
      // STATX_GID | STATX_INO, each of which the kernel must say it filled.
      const wanted = 0x1 | 0x2 | 0x10 | 0x100;
      final result = _statx(descriptor, empty, 0x1000, wanted, buffer);
      final errno = _errnoAfter(result);
      if (result != 0) _throw(errno, 'statx', '');
      final filled = buffer.cast<ffi.Uint32>().value;
      if (filled & wanted != wanted) {
        throw const FileSystemException(
          'statx left the type, mode, group or inode out',
        );
      }
      final major = (buffer + 136).cast<ffi.Uint32>().value;
      final minor = (buffer + 140).cast<ffi.Uint32>().value;
      return (
        mode: (buffer + 28).cast<ffi.Uint16>().value,
        group: (buffer + 24).cast<ffi.Uint32>().value,
        identity: (
          device: (major << 32) | minor,
          inode: (buffer + 32).cast<ffi.Uint64>().value,
        ),
      );
    }
    final result = _fstat(descriptor, buffer);
    final errno = _errnoAfter(result);
    if (result != 0) _throw(errno, 'fstat', '');
    return (
      mode: (buffer + 4).cast<ffi.Uint16>().value,
      group: (buffer + 20).cast<ffi.Uint32>().value,
      identity: (
        device: buffer.cast<ffi.Int32>().value,
        inode: (buffer + 8).cast<ffi.Uint64>().value,
      ),
    );
  } finally {
    malloc.free(empty);
    calloc.free(buffer);
  }
}

/// The path the kernel has for an open descriptor, links resolved.
String _realPath(int descriptor) {
  const size = 4096;
  final buffer = calloc<ffi.Uint8>(size + 1);
  try {
    if (_isLinux) {
      return _withNative('/proc/self/fd/$descriptor', (p) {
        final n = _readlink(p, buffer, size);
        final errno = _errnoAfter(n);
        if (n < 0) _throw(errno, 'readlink', '/proc/self/fd/$descriptor');
        // A full buffer may be a cut path: refuse rather than use it.
        if (n >= size) _throw(_nameTooLong, 'readlink', '');
        return buffer.cast<Utf8>().toDartString(length: n);
      });
    }
    // F_GETPATH, into a buffer of at least MAXPATHLEN (1024).
    final result = _fcntlPath(descriptor, 50, buffer);
    final errno = _errnoAfter(result);
    if (result < 0) _throw(errno, 'fcntl', '');
    return buffer.cast<Utf8>().toDartString();
  } finally {
    calloc.free(buffer);
  }
}

void _setMode(int descriptor, int mode) {
  final result = _fchmod(descriptor, mode);
  final errno = _errnoAfter(result);
  if (result != 0) _throw(errno, 'chmod', '');
}

/// Gives the descriptor's file the group [group], keeping its owner; does
/// nothing when it already has that group.
void _setGroup(int descriptor, int group) {
  if (_statOf(descriptor).group == group) return;
  // An owner of (uid_t)-1 leaves the owner as it is.
  final result = _fchown(descriptor, 0xFFFFFFFF, group);
  final errno = _errnoAfter(result);
  if (result != 0) _throw(errno, 'chown', '');
}

void _close(int descriptor) => _closeNative(descriptor);

T _withNative<T>(String text, T Function(ffi.Pointer<Utf8>) use) {
  final native = text.toNativeUtf8();
  try {
    return use(native);
  } finally {
    malloc.free(native);
  }
}

/// The exception dart:io would have thrown for [errno].
Never _throw(int errno, String operation, String path) {
  final error = OSError(_strerror(errno).toDartString(), errno);
  if (errno == _noSuchFile) throw PathNotFoundException(path, error, operation);
  throw FileSystemException(operation, path, error);
}
