/// Runs one suit's file driver for one run of its unit, one of two ways.
///
/// Today, taking the airlock's file grants (see `FileDriver`):
///
///     FILE_DRIVER_SUIT=suit-3 \
///       FILE_DRIVER_ROOT=/srv/intersyntactic/suit-3 \
///       FILE_DRIVER_LOGBOOK_WRITE_SOCKET=/run/intersyntactic-logbook/logbook.sock \
///       FILE_DRIVER_LOGBOOK_READ_SOCKET=/run/intersyntactic-logbook-read/logbook.sock \
///       dart run is_file_driver:service
///
/// From the cutover, as the unit of the suit's file driver, taking the file
/// actions the airlock allows it (see `FileTakeEntries`), when `DRIVER_NAME`
/// is set. It must name the suit's own file driver, `file-driver-suit-3`
/// here, so a unit never takes another suit's actions with this suit's
/// files:
///
///     DRIVER_NAME=file-driver-suit-3 \
///       FILE_DRIVER_SUIT=suit-3 \
///       FILE_DRIVER_ROOT=/srv/intersyntactic/suit-3 \
///       LOGBOOK_WRITE_SOCKET=/run/intersyntactic-logbook/logbook.sock \
///       LOGBOOK_READ_SOCKET=/run/intersyntactic-logbook-read/logbook.sock \
///       dart run is_file_driver:service
///
/// The grant way's socket variables must then be unset: a unit names one
/// way.
///
/// Either way, systemd sets `INVOCATION_ID`, this run's id, and
/// `WATCHDOG_USEC` when the unit has `WatchdogSec=`. With it the driver
/// tells systemd it is alive at half that interval, through
/// `systemd-notify` (the unit needs `NotifyAccess=all`), and stops telling
/// it once one grant or action has taken the whole interval, so a hung
/// driver is stopped. `FILE_DRIVER_MAX_BYTES` is the most a file may hold to
/// be read, or a text to be written: 8 MiB unless set.
///
/// Exits 78 when it cannot start as configured, or when the logbook refuses
/// its serving entry or its subscription, which a restart would not change.
/// Taking grants, it exits 1 when it stops serving, and 0 on SIGTERM or
/// SIGINT. Taking actions, on SIGTERM or SIGINT it lets the action in hand
/// finish and record its outcome, then exits 0; if it stops on its own, it
/// does the same and exits 1.
library;

import 'dart:async';
import 'dart:io';

import 'package:is_airlock_api/is_airlock_api.dart' show UnitRun, fileDriverOf;
import 'package:is_logbook_format/is_logbook_format.dart' show DriverName;
import 'package:is_airlock_api/is_airlock_api.dart' as airlock show FileDriver;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart';
import 'package:is_file_driver/is_file_driver.dart';
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart'
    show Run;
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart';
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart'
    show UserId;

Future<void> main() async {
  final env = Platform.environment;
  final suit =
      Suit.parse(_setting(env, 'FILE_DRIVER_SUIT')) ??
      _fail('FILE_DRIVER_SUIT is not a suit (${env['FILE_DRIVER_SUIT']})');
  final root = Directory(_setting(env, 'FILE_DRIVER_ROOT'));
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
  switch (env['DRIVER_NAME']) {
    case null:
      await _takeGrants(env, suit, files);
    case final name when DriverName.parse(name) == fileDriverOf(suit):
      await _takeAllowedActions(env, airlock.FileDriver(suit), files);
    case final name:
      _fail(
        'DRIVER_NAME is $name; this unit serves $suit\'s files, so it '
        'must be ${fileDriverOf(suit)}',
      );
  }
}

Future<void> _takeGrants(
  Map<String, String> env,
  Suit suit,
  FilesUnderRoot files,
) async {
  final run =
      Run.parse(_setting(env, 'INVOCATION_ID')) ??
      _fail('INVOCATION_ID is not a run id (${env['INVOCATION_ID']})');
  final writer = LogbookWriter(
    _setting(env, 'FILE_DRIVER_LOGBOOK_WRITE_SOCKET'),
  );
  final reader = LogbookReader(
    _setting(env, 'FILE_DRIVER_LOGBOOK_READ_SOCKET'),
  );
  final driver = FileDriver(
    suit: suit,
    run: run,
    files: files,
    writeEntry: writer.write,
    subscribe: reader.subscribe,
  );
  _pingTheWatchdog(env, driver.isAlive);
  for (final signal in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
    signal.watch().listen((_) => exit(0));
  }

  stdout.writeln('serving $suit in ${files.root.path}, run $run');
  try {
    await driver.serve();
  } on Object catch (e) {
    stderr.writeln('is_file_driver service: $e');
    exit(1);
  }
}

Future<void> _takeAllowedActions(
  Map<String, String> env,
  airlock.FileDriver driver,
  FilesUnderRoot files,
) async {
  for (final name in [
    'FILE_DRIVER_LOGBOOK_WRITE_SOCKET',
    'FILE_DRIVER_LOGBOOK_READ_SOCKET',
  ]) {
    if (env.containsKey(name)) {
      _fail('$name is set with DRIVER_NAME; a unit names one way');
    }
  }
  final run =
      UnitRun.fromEnvironment(env) ??
      _fail('INVOCATION_ID is not a run id (${env['INVOCATION_ID']})');
  final reader = LogbookReader(_setting(env, 'LOGBOOK_READ_SOCKET'));
  final writer = LogbookWriter(_setting(env, 'LOGBOOK_WRITE_SOCKET'));
  final number = _ownUid();
  final user =
      UserId.parse(number) ?? _fail('runs as uid $number, which names no one');
  final actions = OneFileActionAtATime(files);
  final calls = LogbookCallsInHand();
  final loop = DriverUnitTakeLoop(
    entries: FileTakeEntries(driver: driver, run: run, user: user),
    subscribe: calls.timingFirstDelivery(reader.subscribe),
    write: calls.timing(writer.write),
    perform: actions.perform,
  );
  _pingTheWatchdog(
    env,
    (limit) => actions.isAlive(limit) && calls.isAlive(limit),
  );
  final stop = Completer<void>();
  for (final signal in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
    signal.watch().listen((_) {
      if (!stop.isCompleted) stop.complete();
    });
  }

  stdout.writeln(
    'taking file actions allowed to ${driver.name} in ${files.root.path} '
    'as uid $number, run ${run.id}',
  );
  // close() waits for the action in hand and its outcome, so a stop during
  // a write lets it finish rather than leave it "may have run"; actions still
  // waiting their turn answer NothingRan.
  Future<void> closeTheLoop() {
    actions.stop();
    return loop.close();
  }

  unawaited(stop.future.then((_) => closeTheLoop()));
  var stoppedOnItsOwn = false;
  try {
    await loop.run();
  } on ServingRefused catch (e) {
    _fail('$e');
  } on ReadRefused catch (e) {
    _fail('the logbook refused its subscription: ${e.why}');
  } on Object catch (e) {
    stderr.writeln('is_file_driver service: $e');
    stoppedOnItsOwn = true;
  }
  // Whatever ended run(), the process ends here once nothing is in flight:
  // 0 when a signal asked it to stop, 1 when it stopped on its own.
  await closeTheLoop();
  exit(stop.isCompleted && !stoppedOnItsOwn ? 0 : 1);
}

/// Tells systemd the driver is alive at half `WATCHDOG_USEC`, while
/// [isAlive] holds for that interval; nothing when the unit has no watchdog.
void _pingTheWatchdog(
  Map<String, String> env,
  bool Function(Duration limit) isAlive,
) {
  final raw = env['WATCHDOG_USEC'];
  if (raw == null) return;
  final interval = switch (int.tryParse(raw)) {
    final usec? when usec >= 1000000 => Duration(microseconds: usec),
    _ => _fail('WATCHDOG_USEC: not at least a second ($raw)'),
  };
  final notify = _systemdNotify() ?? _fail('no systemd-notify');
  // A ping that fails is said on stderr: otherwise the watchdog's stop of
  // a healthy driver would look like a hang.
  Timer.periodic(interval ~/ 2, (_) async {
    if (!isAlive(interval)) return;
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

/// `systemd-notify` from `/usr/bin` or `/bin`, never from the PATH.
String? _systemdNotify() => [
  '/usr/bin/systemd-notify',
  '/bin/systemd-notify',
].where((path) => File(path).existsSync()).firstOrNull;

/// This process's uid, from `id` in `/usr/bin` or `/bin`, never from the
/// PATH: every take names it.
int _ownUid() {
  final id =
      [
        '/usr/bin/id',
        '/bin/id',
      ].where((p) => File(p).existsSync()).firstOrNull ??
      _fail('no id in /usr/bin or /bin');
  try {
    return int.tryParse(Process.runSync(id, ['-u']).stdout.toString().trim()) ??
        _fail('id -u gave no uid');
  } on ProcessException catch (e) {
    _fail('id -u: $e');
  }
}

String _setting(Map<String, String> env, String name) =>
    env[name] ?? _fail('$name is not set');

Never _fail(String why) {
  stderr.writeln('is_file_driver service: $why');
  exit(78);
}
