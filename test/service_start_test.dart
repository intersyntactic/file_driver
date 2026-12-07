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
      'FILE_DRIVER_SUIT': 'suit-1',
      'FILE_DRIVER_ROOT': root.path,
      'INVOCATION_ID': '0123456789abcdef0123456789abcdef',
      'LOGBOOK_READ_SOCKET': '${root.path}/r.sock',
      'LOGBOOK_WRITE_SOCKET': '${root.path}/w.sock',
      ...env,
    },
  );

  test('refuses to take another suit\'s actions', () async {
    final r = await start({'DRIVER_NAME': 'file-driver-suit-2'});
    expect(r.exitCode, 78, reason: '${r.stderr}');
    expect('${r.stderr}', contains('must be file-driver-suit-1'));
  });

  test('refuses a name that is no file driver\'s', () async {
    for (final name in ['program-driver-suit-1', 'web-driver', 'no such']) {
      final r = await start({'DRIVER_NAME': name});
      expect(r.exitCode, 78, reason: name);
      expect('${r.stderr}', contains('must be file-driver-suit-1'));
    }
  });

  test('refuses the grant way\'s sockets beside DRIVER_NAME', () async {
    final r = await start({
      'DRIVER_NAME': 'file-driver-suit-1',
      'FILE_DRIVER_LOGBOOK_WRITE_SOCKET': '${root.path}/old.sock',
    });
    expect(r.exitCode, 78, reason: '${r.stderr}');
    expect('${r.stderr}', contains('a unit names one way'));
  });

  test('refuses to start without its run\'s id', () async {
    final r = await start({
      'DRIVER_NAME': 'file-driver-suit-1',
      'INVOCATION_ID': 'not a run',
    });
    expect(r.exitCode, 78, reason: '${r.stderr}');
    expect('${r.stderr}', contains('INVOCATION_ID'));
  });

  test('the stop hook refuses to record another suit\'s stop', () async {
    final r = await start({
      'DRIVER_NAME': 'file-driver-suit-2',
      'SERVICE_RESULT': 'success',
    }, program: 'bin/stopped.dart');
    expect(r.exitCode, 78, reason: '${r.stderr}');
    expect('${r.stderr}', contains('must be file-driver-suit-1'));
  });

  test(
    'the stop hook refuses the grant way\'s sockets beside DRIVER_NAME',
    () async {
      final r = await start({
        'DRIVER_NAME': 'file-driver-suit-1',
        'SERVICE_RESULT': 'success',
        'FILE_DRIVER_LOGBOOK_READ_SOCKET': '${root.path}/old.sock',
      }, program: 'bin/stopped.dart');
      expect(r.exitCode, 78, reason: '${r.stderr}');
      expect('${r.stderr}', contains('a unit names one way'));
    },
  );
}
