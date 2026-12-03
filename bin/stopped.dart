/// Records that one run of a suit's file driver stopped: the unit's
/// `ExecStopPost=`, which runs as the driver's user and sees the run's own
/// `INVOCATION_ID` and systemd's `SERVICE_RESULT`:
///
///     ExecStopPost=/path/to/stopped
///
/// with `FILE_DRIVER_SUIT` and `FILE_DRIVER_LOGBOOK_WRITE_SOCKET` set as for
/// the service. The airlock then answers each grant the run left: those it
/// never took, `NothingRan`, and those it took, `StoppedPartway`.
///
/// Exits 0 once `file-driver-stopped` is recorded, 1 when it isn't, and 78
/// when it cannot run as configured.
library;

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
  final given = setting('SERVICE_RESULT');
  // The stop is recorded whatever systemd reports: a refused result would
  // leave the run's grants waiting for the next run.
  final parsed = ServiceResult.parse(given);
  if (parsed == null) {
    stderr.writeln(
      'is_file_driver stopped: SERVICE_RESULT "$given" is not in '
      'systemd\'s form; recording $_unknownResult',
    );
  }
  final result = parsed ?? _unknownResult;
  final writer = LogbookWriter(setting('FILE_DRIVER_LOGBOOK_WRITE_SOCKET'));
  switch (await writer.write(
    fileDriverStoppedKind,
    entryBody(FileDriverStopped(suit: suit, run: run, result: result).toJson()),
  )) {
    case Written() || AlreadyRecorded():
      exit(0);
    case final other &&
        (NotTip() || WriteRefused() || WriteFailed() || Unanswered()):
      stderr.writeln('is_file_driver stopped: not recorded: $other');
      exit(1);
  }
}

final _unknownResult = ServiceResult.parse('unknown')!;

Never _fail(String why) {
  stderr.writeln('is_file_driver stopped: $why');
  exit(78);
}
