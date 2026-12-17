import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show Kind;

/// A logbook in memory, keeping the rules the driver relies on: an entry is
/// its bytes, so the same bytes again are [AlreadyRecorded]; an entry naming
/// a previous that is not its chain's tip is [NotTip]; and, as the logbook's
/// read socket does from 0.7.0, a reader granted [reads] may subscribe only
/// to kinds it is granted, starting only after an entry it may see.
final class InMemoryLogbook {
  InMemoryLogbook({required this.reads});

  /// The kinds the reader is granted. Required, so no test can run without
  /// the grant check by leaving it out.
  final Set<Kind> reads;

  final entries = <Entry>[];
  final _chainOf = <ObjectId, ObjectId>{};
  final _tipOf = <ObjectId, ObjectId>{};
  final _live = <(StreamController<Subscribed>, Set<Kind>?)>[];

  /// What the next write answers instead of recording, when set.
  WriteResult? Function(Kind kind)? refuse;

  Future<WriteResult> write(
    Kind kind,
    List<int> body, {
    ObjectId? previous,
  }) async {
    if (refuse?.call(kind) case final refused?) return refused;
    final recorded = [
      ...utf8.encode('${kind.name}\n${previous?.hex ?? '-'}\n'),
      ...body,
    ];
    final id = ObjectId.of(Uint8List.fromList(recorded));
    if (_chainOf.containsKey(id)) return AlreadyRecorded(id);
    final ObjectId chain;
    if (previous == null) {
      chain = id;
    } else {
      chain = _chainOf[previous]!;
      if (_tipOf[chain] != previous) return NotTip(_tipOf[chain]!);
    }
    _chainOf[id] = chain;
    _tipOf[chain] = id;
    final entry = Entry(
      id: id,
      kind: kind,
      previous: previous,
      trajectory: null,
      recorded: Uint8List.fromList(recorded),
    );
    entries.add(entry);
    for (final (out, kinds) in _live) {
      if (kinds == null || kinds.contains(kind)) out.add(entry);
    }
    return Written(id);
  }

  Stream<Subscribed> subscribe({Set<Kind>? kinds, ObjectId? from}) {
    if (kinds == null || !reads.containsAll(kinds)) {
      return Stream.error(StateError('refused: kinds not granted'));
    }
    if (from != null &&
        !entries.any((e) => e.id == from && reads.contains(e.kind))) {
      return Stream.error(StateError('refused unknown ${from.hex}'));
    }
    final out = StreamController<Subscribed>();
    final start = from == null
        ? 0
        : entries.indexWhere((e) => e.id == from) + 1;
    for (final e in entries.skip(start)) {
      if (kinds.contains(e.kind)) out.add(e);
    }
    out.add(CaughtUp(entries.lastOrNull?.id));
    _live.add((out, kinds));
    return out.stream;
  }

  List<Entry> of(Kind kind) => entries.where((e) => e.kind == kind).toList();

  Map<String, Object?> bodyOf(Entry e) =>
      jsonDecode(utf8.decode(e.body))
          as Map<String, Object?>; // cast-ok: test reads its own JSON
}
