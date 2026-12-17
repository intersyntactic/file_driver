/// Records that one run of a suit's file driver stopped: the unit's
/// `ExecStopPost=`, which runs as the driver's user and sees the run's own
/// `INVOCATION_ID` and systemd's `SERVICE_RESULT`:
///
///     ExecStopPost=/path/to/stopped
///
/// with the variables the service has. `DRIVER_NAME` must name the suit's
/// own file driver; it writes `driver-process-stopped` to
/// `LOGBOOK_WRITE_SOCKET`.
///
/// Exits 0 once the stop is recorded, 1 when it isn't, and 78 when it
/// cannot run as configured.
library;

import 'dart:io';

import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show DriverProcessStopped, ServiceResult, UnitRun;
import 'package:is_file_driver/is_file_driver.dart'
    show fileDriverNameFor, fileDriverServing;
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show Kind;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart';

Future<void> main() async {
  final env = Platform.environment;
  String setting(String name) => env[name] ?? _fail('$name is not set');
  final suit =
      Suit.parse(setting('FILE_DRIVER_SUIT')) ??
      _fail('FILE_DRIVER_SUIT is not a suit (${env['FILE_DRIVER_SUIT']})');
  final id = setting('INVOCATION_ID');
  final given = setting('SERVICE_RESULT');
  final name = setting('DRIVER_NAME');
  final driver =
      fileDriverServing(suit, name) ??
      _fail(
        'DRIVER_NAME is $name; this unit serves ${suit.name}\'s files, so it '
        'must be ${fileDriverNameFor(suit)}',
      );
  // The stop is recorded whatever systemd reports: a refused result would
  // leave the run's work waiting for the next run.
  final result =
      ServiceResult.parse(given) ??
      () {
        stderr.writeln(
          'is_file_driver stopped: SERVICE_RESULT "$given" is not in '
          'systemd\'s form; recording unknown',
        );
        return ServiceResult.parse('unknown')!;
      }();
  final body = DriverProcessStopped(
    driver: driver.name,
    run: UnitRun.parse(id) ?? _fail('INVOCATION_ID is not a run id ($id)'),
    result: result,
  ).toEntryBody();
  switch (await LogbookWriter(setting('LOGBOOK_WRITE_SOCKET'))
      .write(Kind.driverProcessStopped, body)) {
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
