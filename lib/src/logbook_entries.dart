import 'dart:convert';

import 'package:checked_json/checked_json.dart';
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_logbook_format/is_logbook_format.dart' show Kind;
import 'package:is_shapes/is_shapes.dart';

Kind _kind(FileGrantEntryKind kind) => Kind.parse(kind.wire)!;

final fileRequestGrantedKind = _kind(FileGrantEntryKind.granted);
final fileRequestTakenKind = _kind(FileGrantEntryKind.taken);
final fileDriverServingKind = _kind(FileGrantEntryKind.serving);
final fileDriverStoppedKind = _kind(FileGrantEntryKind.stopped);
final outcomeOfProposedActionKind = Kind.parse('outcome-of-proposed-action')!;

/// [json] as an entry's body.
List<int> bodyOf(JsonObject json) => utf8.encode(jsonEncode(json));

/// [body] read as JSON, refusing duplicate keys and unsafe integers; null
/// when it isn't UTF-8 or a JSON object.
JsonObject? jsonIn(List<int> body) {
  try {
    return JsonObject.decode(utf8.decode(body));
  } on FormatException {
    return null;
  }
}

/// The body agent_loop matches to its proposal: exactly the two keys the
/// airlock's own outcomes carry.
List<int> outcomeBody(EntryId proposed, Object? result) =>
    utf8.encode(jsonEncode({'proposed': proposed.hex, 'result': result}));
