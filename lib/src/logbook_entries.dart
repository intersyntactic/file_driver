import 'dart:convert';

import 'package:checked_json/checked_json.dart';
import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_format/is_logbook_format.dart' show Kind;

// These codecs are local until the four kinds move into a vocabulary both
// the driver and the airlock read; the airlock keeps its own copy until then.

/// A suit's name, `suit-<n>`: the identity the loop's programs run as, and
/// the one whose grants a driver takes.
final class Suit {
  const Suit._(this.name);

  final String name;

  /// [name] as a suit, or null when it isn't `suit-` and a number.
  static Suit? parse(String name) =>
      RegExp(r'^suit-[1-9][0-9]*$').hasMatch(name) ? Suit._(name) : null;

  @override
  bool operator ==(Object other) => other is Suit && other.name == name;

  @override
  int get hashCode => name.hashCode;

  @override
  String toString() => name;
}

/// One run of a driver's unit: systemd's `$INVOCATION_ID`, new each time the
/// unit starts, and seen by `ExecStopPost=` as well. It makes each run's
/// `serving` and `stopped` new bytes, and lets a `stopped` name its run.
final class Run {
  const Run._(this.id);

  final String id;

  /// [id] as a run, or null when it isn't 32 lowercase hex digits, the form
  /// systemd gives it.
  static Run? parse(String id) =>
      RegExp(r'^[0-9a-f]{32}$').hasMatch(id) ? Run._(id) : null;

  @override
  bool operator ==(Object other) => other is Run && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => id;
}

final fileRequestGrantedKind = Kind.parse('file-request-granted')!;
final fileDriverServingKind = Kind.parse('file-driver-serving')!;
final fileDriverStoppedKind = Kind.parse('file-driver-stopped')!;
final fileRequestTakenKind = Kind.parse('file-request-taken')!;
final outcomeOfProposedActionKind = Kind.parse('outcome-of-proposed-action')!;

/// Whom a grant is for and which proposal it answers: all a driver needs to
/// take it and record an outcome, whatever else its body holds.
typedef GrantAddress = ({ObjectId proposed, Suit suit});

/// [body]'s `proposed` and `suit`, read without refusing other keys, so a
/// grant for this suit is answered even when the rest of it doesn't decode;
/// null when either can't be read.
GrantAddress? readGrantAddress(List<int> body) {
  try {
    final json = JsonObject.decode(utf8.decode(body));
    return (
      proposed: json.parsed('proposed', ObjectId.parse, 'an entry id'),
      suit: json.parsed('suit', Suit.parse, 'a suit'),
    );
  } on FormatException {
    return null;
  }
}

/// A `file-request-granted` body: the proposal it grants, the suit whose
/// driver carries it out, and the request, still JSON so that one which
/// doesn't decode can be answered rather than dropped.
typedef Grant = ({ObjectId proposed, Suit suit, Object? request});

/// [body] read as a grant; throws a [FormatException] naming the field when
/// it isn't one.
Grant readGrant(List<int> body) =>
    JsonObject.decode(utf8.decode(body)).strictly(
      (r) => (
        proposed: r.parsed('proposed', ObjectId.parse, 'an entry id'),
        suit: r.parsed('suit', Suit.parse, 'a suit'),
        request: r.raw('request'),
      ),
    );

List<int> servingBody(Suit suit, Run run) =>
    utf8.encode(jsonEncode({'suit': suit.name, 'run': run.id}));

/// [result] is systemd's `$SERVICE_RESULT`, recorded as given: it is for
/// whoever reads the log, and nothing branches on it.
List<int> stoppedBody(Suit suit, Run run, String result) => utf8.encode(
  jsonEncode({'suit': suit.name, 'run': run.id, 'result': result}),
);

List<int> takenBody(ObjectId proposed) =>
    utf8.encode(jsonEncode({'proposed': proposed.hex}));

/// The body agent_loop matches to its proposal: exactly the two keys the
/// airlock's own outcomes carry.
List<int> outcomeBody(ObjectId proposed, Object? result) =>
    utf8.encode(jsonEncode({'proposed': proposed.hex, 'result': result}));
