import 'dart:io';

import 'package:test/test.dart';

/// The service's and the stop hook's start checks when they serve as the
/// suit's file driver: each case exits 78 before it opens a socket, so none
/// needs a logbook.
void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('service_start'));
  tearDown(() => root.deleteSync(recursive: true));

  Future<ProcessResult> start(
    Map<String, String> env, {
    String program = 'bin/service.dart',
  }) => Process.run(
    Platform.resolvedExecutable,
    ['run', program],
    includeParentEnvironment: false,
    environment: {
      'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
      'HOME': Platform.environment['HOME'] ?? root.path,
      'FILE_DRIVER_SUIT': 'test-suit-1',
      'FILE_DRIVER_ROOT': root.path,
      'INVOCATION_ID': '0123456789abcdef0123456789abcdef',
      'LOGBOOK_READ_SOCKET': '${root.path}/r.sock',
      'LOGBOOK_WRITE_SOCKET': '${root.path}/w.sock',
      ...env,
    },
  );

  test('refuses to take another suit\'s actions', () async {
    for (final name in [
      'test-file-driver-suit-2',
      'other-file-driver-suit-1',
    ]) {
      final r = await start({'DRIVER_NAME': name});
      expect(r.exitCode, 78, reason: name);
      expect('${r.stderr}', contains('must be test-file-driver-suit-1'));
    }
  });

  test('refuses a name that is no file driver\'s', () async {
    for (final name in [
      'test-program-driver-suit-1',
      'file-driver-suit-1',
      'web-driver',
      'no such',
    ]) {
      final r = await start({'DRIVER_NAME': name});
      expect(r.exitCode, 78, reason: name);
      expect('${r.stderr}', contains('must be test-file-driver-suit-1'));
    }
  });

  test('refuses a suit named without its agency', () async {
    final r = await start({
      'DRIVER_NAME': 'test-file-driver-suit-1',
      'FILE_DRIVER_SUIT': 'suit-1',
    });
    expect(r.exitCode, 78, reason: '${r.stderr}');
    expect('${r.stderr}', contains('FILE_DRIVER_SUIT is not a suit'));
  });

  test('serves root as root\'s file driver in any agency, and refuses a '
      'numbered suit\'s driver for it', () async {
    // Past the name check, the bad run id stops it before any socket.
    final ok = await start({
      'FILE_DRIVER_SUIT': 'root',
      'DRIVER_NAME': 'test-file-driver-root',
      'INVOCATION_ID': 'not a run',
    });
    expect(ok.exitCode, 78, reason: '${ok.stderr}');
    expect('${ok.stderr}', contains('INVOCATION_ID'));
    final refused = await start({
      'FILE_DRIVER_SUIT': 'root',
      'DRIVER_NAME': 'test-file-driver-suit-1',
    });
    expect(refused.exitCode, 78, reason: '${refused.stderr}');
    expect('${refused.stderr}', contains('must be <agency>-file-driver-root'));
  });

  test('refuses to start without DRIVER_NAME', () async {
    final r = await start({});
    expect(r.exitCode, 78, reason: '${r.stderr}');
    expect('${r.stderr}', contains('DRIVER_NAME is not set'));
  });

  test('refuses to start without its run\'s id', () async {
    final r = await start({
      'DRIVER_NAME': 'test-file-driver-suit-1',
      'INVOCATION_ID': 'not a run',
    });
    expect(r.exitCode, 78, reason: '${r.stderr}');
    expect('${r.stderr}', contains('INVOCATION_ID'));
  });

  test('the stop hook refuses to record another suit\'s stop', () async {
    final r = await start({
      'DRIVER_NAME': 'test-file-driver-suit-2',
      'SERVICE_RESULT': 'success',
    }, program: 'bin/stopped.dart');
    expect(r.exitCode, 78, reason: '${r.stderr}');
    expect('${r.stderr}', contains('must be test-file-driver-suit-1'));
  });

  test('the stop hook refuses to start without DRIVER_NAME', () async {
    final r = await start({
      'SERVICE_RESULT': 'success',
    }, program: 'bin/stopped.dart');
    expect(r.exitCode, 78, reason: '${r.stderr}');
    expect('${r.stderr}', contains('DRIVER_NAME is not set'));
  });
}
