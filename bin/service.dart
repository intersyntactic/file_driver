/// Runs one suit's file driver (see `FileDriver`) for one run of its unit:
///
///     FILE_DRIVER_SUIT=suit-3 \
///       FILE_DRIVER_ROOT=/srv/intersyntactic/suit-3 \
///       FILE_DRIVER_LOGBOOK_WRITE_SOCKET=/run/intersyntactic-logbook/logbook.sock \
///       FILE_DRIVER_LOGBOOK_READ_SOCKET=/run/intersyntactic-logbook-read/logbook.sock \
///       dart run is_file_driver:service
///
/// systemd sets `INVOCATION_ID`, this run's id, and `WATCHDOG_USEC` when the
/// unit has `WatchdogSec=`. With it the driver tells systemd it is alive at
/// half that interval, through `systemd-notify` (the unit needs
/// `NotifyAccess=all`), and stops telling it once one grant has taken the
/// whole interval, so a hung driver is stopped. `FILE_DRIVER_MAX_BYTES` is
/// the most a file may hold to be read, or a text to be written: 8 MiB
/// unless set.
///
/// Exits 78 when it cannot start as configured, 1 when it stops serving.
/// On SIGTERM or SIGINT it exits 0.
library;

import 'dart:async';
import 'dart:io';

import 'package:is_file_driver/is_file_driver.dart';
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart';

Future<void> main() async {
  final env = Platform.environment;
  String setting(String name) => env[name] ?? _fail('$name is not set');
  final suit =
      Suit.parse(setting('FILE_DRIVER_SUIT')) ??
      _fail('FILE_DRIVER_SUIT is not a suit (${env['FILE_DRIVER_SUIT']})');
  final run =
      Run.parse(setting('INVOCATION_ID')) ??
      _fail('INVOCATION_ID is not a run id (${env['INVOCATION_ID']})');
  final root = Directory(setting('FILE_DRIVER_ROOT'));
  if (!root.existsSync()) _fail('no folder ${root.path}');
  final maxBytes = switch (env['FILE_DRIVER_MAX_BYTES']) {
    null => FilesUnderRoot.defaultMaxBytes,
    final raw => switch (int.tryParse(raw)) {
      final bytes? when bytes > 0 => bytes,
      _ => _fail('FILE_DRIVER_MAX_BYTES: not a number of bytes ($raw)'),
    },
  };
  final files = FilesUnderRoot(root, maxBytes: maxBytes);
  if (files.whyNothingCanBeOpened() case final why?) {
    _fail('cannot open files beneath the root: $why');
  }
  final writer = LogbookWriter(setting('FILE_DRIVER_LOGBOOK_WRITE_SOCKET'));
  final reader = LogbookReader(setting('FILE_DRIVER_LOGBOOK_READ_SOCKET'));
  final driver = FileDriver(
    suit: suit,
    run: run,
    files: files,
    writeEntry: writer.write,
    subscribe: reader.subscribe,
  );

  if (env['WATCHDOG_USEC'] case final raw?) {
    final interval = switch (int.tryParse(raw)) {
      final usec? when usec >= 1000000 => Duration(microseconds: usec),
      _ => _fail('WATCHDOG_USEC: not at least a second ($raw)'),
    };
    final notify = _systemdNotify() ?? _fail('no systemd-notify');
    // A ping that fails is said on stderr: otherwise the watchdog's stop of
    // a healthy driver would look like a hang.
    Timer.periodic(interval ~/ 2, (_) async {
      if (!driver.isAlive(interval)) return;
      try {
        final r = await Process.run(notify, ['WATCHDOG=1']);
        if (r.exitCode != 0) {
          stderr.writeln(
            'is_file_driver service: systemd-notify exit ${r.exitCode}: '
            '${'${r.stderr}'.trim()}',
          );
        }
      } on ProcessException catch (e) {
        stderr.writeln('is_file_driver service: systemd-notify: $e');
      }
    });
  }
  for (final signal in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
    signal.watch().listen((_) => exit(0));
  }

  stdout.writeln('serving $suit in ${root.path}, run $run');
  try {
    await driver.serve();
  } on Object catch (e) {
    stderr.writeln('is_file_driver service: $e');
    exit(1);
  }
}

/// `systemd-notify` from `/usr/bin` or `/bin`, never from the PATH.
String? _systemdNotify() => [
  '/usr/bin/systemd-notify',
  '/bin/systemd-notify',
].where((path) => File(path).existsSync()).firstOrNull;

Never _fail(String why) {
  stderr.writeln('is_file_driver service: $why');
  exit(78);
}
