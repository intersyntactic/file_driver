import 'dart:convert';
import 'dart:io';

import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';

/// The caller's side of the socket, as the airlock holds its own: one
/// request in the vocabularies' JSON, then one answer line. An answer that never
/// comes is [StoppedPartway], since the caller can't know what ran; the tests
/// that look for one read the socket themselves.
final class CallerOverSocket implements ReadsAndWritesFiles {
  CallerOverSocket(this.socket);

  final File socket;

  @override
  Future<Outcome<ReadResult>> read(RelativePath path) =>
      _ask(ReadFileRequest(path), (json, _) => ReadResult.fromJson(json));

  @override
  Future<Outcome<BytesReadResult>> readBytes(RelativePath path) => _ask(
    ReadFileBytesRequest(path),
    (json, _) => BytesReadResult.fromJson(json),
  );

  @override
  Future<Outcome<Wrote>> write(FileText file) =>
      _ask(WriteFileRequest(file), (json, _) => Wrote.fromJson(json));

  Future<Outcome<O>> _ask<O>(
    FileRequest request,
    O Function(Object? json, String field) decodeOutput,
  ) async {
    final s = await Socket.connect(
      InternetAddress(socket.path, type: InternetAddressType.unix),
      0,
    );
    s.add(utf8.encode(jsonEncode(request.toJson())));
    await s.close();
    final answer = await utf8.decoder.bind(s).join();
    if (answer.isEmpty) {
      return const StoppedPartway(why: 'no answer', done: null);
    }
    return decodeOutcome(jsonDecode(answer), decodeOutput);
  }
}
