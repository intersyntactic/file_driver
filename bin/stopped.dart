/// Records that one run of a suit's file driver stopped: the unit's
/// `ExecStopPost=`, which runs as the driver's user and sees the run's own
/// `INVOCATION_ID` and systemd's `SERVICE_RESULT`:
///
///     ExecStopPost=/path/to/stopped
///
/// with the variables the service has. Taking grants (no `DRIVER_NAME`),
/// it writes `file-driver-stopped` to `FILE_DRIVER_LOGBOOK_WRITE_SOCKET`,
/// and the airlock answers each grant the run left: those it never took,
/// `NothingRan`, and those it took, `StoppedPartway`. With `DRIVER_NAME`,
/// which must name the suit's own file driver, it writes
/// `driver-process-stopped` to `LOGBOOK_WRITE_SOCKET`.
///
/// Exits 0 once the stop is recorded, 1 when it isn't, and 78 when it
/// cannot run as configured.
library;

import 'dart:io';

import 'package:is_airlock_api/is_airlock_api.dart'
    show DriverName, DriverProcessStopped, UnitRun, fileDriverOf;
import 'package:is_airlock_api/is_airlock_api.dart'
    as airlock
    show ServiceResult;
import 'package:is_file_driver/is_file_driver.dart';
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_format/is_logbook_format.dart' show Kind;
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart';

Future<void> main() async {
  final env = Platform.environment;
  String setting(String name) => env[name] ?? _fail('$name is not set');
  final suit =
      Suit.parse(setting('FILE_DRIVER_SUIT')) ??
      _fail('FILE_DRIVER_SUIT is not a suit (${env['FILE_DRIVER_SUIT']})');
  final id = setting('INVOCATION_ID');
  Never badRun() => _fail('INVOCATION_ID is not a run id ($id)');
  final given = setting('SERVICE_RESULT');
  // The stop is recorded whatever systemd reports: a refused result would
  // leave the run's work waiting for the next run.
  T orUnknown<T>(T? parsed, T unknown) {
    if (parsed != null) return parsed;
    stderr.writeln(
      'is_file_driver stopped: SERVICE_RESULT "$given" is not in '
      'systemd\'s form; recording unknown',
    );
    return unknown;
  }

  // The service refuses a unit that names both ways, so neither does this.
  if (env.containsKey('DRIVER_NAME')) {
    for (final name in [
      'FILE_DRIVER_LOGBOOK_WRITE_SOCKET',
      'FILE_DRIVER_LOGBOOK_READ_SOCKET',
    ]) {
      if (env.containsKey(name)) {
        _fail('$name is set with DRIVER_NAME; a unit names one way');
      }
    }
  }
  final (kind, body, socket) = switch (env['DRIVER_NAME']) {
    null => (
      fileDriverStoppedKind,
      entryBody(
        FileDriverStopped(
          suit: suit,
          run: Run.parse(id) ?? badRun(),
          result: orUnknown(
            ServiceResult.parse(given),
            ServiceResult.parse('unknown')!,
          ),
        ).toJson(),
      ),
      setting('FILE_DRIVER_LOGBOOK_WRITE_SOCKET'),
    ),
    final name when DriverName.parse(name) == fileDriverOf(suit) => (
      Kind.driverProcessStopped,
      DriverProcessStopped(
        driver: fileDriverOf(suit),
        run: UnitRun.parse(id) ?? badRun(),
        result: orUnknown(
          airlock.ServiceResult.parse(given),
          airlock.ServiceResult.parse('unknown')!,
        ),
      ).toEntryBody(),
      setting('LOGBOOK_WRITE_SOCKET'),
    ),
    final name => _fail(
      'DRIVER_NAME is $name; this unit serves $suit\'s files, so it must be '
      '${fileDriverOf(suit)}',
    ),
  };
  switch (await LogbookWriter(socket).write(kind, body)) {
    case Written() || AlreadyRecorded():
      exit(0);
    case final other &&
        (NotTip() || WriteRefused() || WriteFailed() || Unanswered()):
      stderr.writeln('is_file_driver stopped: not recorded: $other');
      exit(1);
  }
}

Never _fail(String why) {
  stderr.writeln('is_file_driver stopped: $why');
  exit(78);
}
