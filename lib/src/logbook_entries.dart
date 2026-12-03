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

/// The kinds the driver asks the logbook to deliver: the grants it takes.
final kindsTheFileDriverSubscribesTo = Set<Kind>.unmodifiable({
  fileRequestGrantedKind,
});

/// Every kind the driver's user must be granted on its `reads:` line in the
/// logbook's sender table: the grants it subscribes to, and its own
/// `serving`, the entry its subscription starts after. The logbook refuses
/// a subscription that starts after an entry the reader may not see.
final kindsTheFileDriverReads = Set<Kind>.unmodifiable({
  ...kindsTheFileDriverSubscribesTo,
  fileDriverServingKind,
});

/// Every kind the driver writes, `serving` and `stopped` included: what its
/// user's lines in the logbook's sender table must list.
final kindsTheFileDriverWrites = Set<Kind>.unmodifiable({
  fileDriverServingKind,
  fileDriverStoppedKind,
  fileRequestTakenKind,
  outcomeOfProposedActionKind,
});

/// [json] as an entry's body: its JSON text in UTF-8.
List<int> entryBody(JsonObject json) => utf8.encode(jsonEncode(json));

/// An entry's [body] read as a JSON object, refusing a repeated key or an
/// unsafe integer; null when it isn't one. Only the airlock writes grants,
/// through is_file_request_vocabulary's `toJson`, so a body this refuses
/// comes from a broken writer, and no reading of it is safe to act on.
JsonObject? jsonObjectOfBody(List<int> body) {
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
