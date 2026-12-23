import 'dart:convert';

import 'package:flutter/services.dart';

/// The font files the app ships for [family].
Future<List<FontFile>> fontFilesOf(String family) async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json'))
          as List<dynamic>;
  final entries = manifest.cast<Map<String, dynamic>>();
  return [
    for (final entry in entries.where((entry) => entry['family'] == family))
      for (final font in entry['fonts'] as List<dynamic>)
        FontFile(await rootBundle.load((font as Map)['asset'] as String)),
  ];
}

/// What the tables of a TrueType or OpenType file say it can draw.
class FontFile {
  FontFile(this._data);

  final ByteData _data;

  /// Every character of the file's character table.
  late final Set<int> characters = _readCharacters();

  /// Whether the file draws [weight] (400 is regular): it is the weight of the
  /// file, or on its weight axis.
  bool hasWeight(int weight) {
    final axes = _table('fvar');
    if (axes == null) return _data.getUint16(_table('OS/2')! + 4) == weight;
    final first = axes + _data.getUint16(axes + 4);
    final count = _data.getUint16(axes + 8);
    final size = _data.getUint16(axes + 10);
    for (var axis = first; axis < first + count * size; axis += size) {
      if (_tag(axis) != 'wght') continue;
      final lightest = _data.getInt32(axis + 4) / 0x10000;
      final heaviest = _data.getInt32(axis + 12) / 0x10000;
      return lightest <= weight && weight <= heaviest;
    }
    return false;
  }

  String _tag(int at) => ascii.decode([
    for (var i = 0; i < 4; i++) _data.getUint8(at + i),
  ], allowInvalid: true);

  /// Where the table [tag] begins, null without one.
  int? _table(String tag) {
    final count = _data.getUint16(4);
    for (var record = 12; record < 12 + count * 16; record += 16) {
      if (_tag(record) == tag) return _data.getUint32(record + 8);
    }
    return null;
  }

  Set<int> _readCharacters() {
    final table = _table('cmap')!;
    final count = _data.getUint16(table + 2);
    return {
      for (var i = 0; i < count; i++)
        ..._charactersIn(table + _data.getUint32(table + 8 + i * 8)),
    };
  }

  /// The characters of one subtable. Only the two forms of Unicode tables are
  /// read: 4, for the first 65,536 characters, and 12, for all.
  Iterable<int> _charactersIn(int subtable) =>
      switch (_data.getUint16(subtable)) {
        4 => _segments(subtable),
        12 => _groups(subtable),
        _ => const [],
      };

  Iterable<int> _segments(int subtable) sync* {
    final width = _data.getUint16(subtable + 6);
    final ends = subtable + 14;
    final starts = ends + width + 2;
    final deltas = starts + width;
    final offsets = deltas + width;
    for (var i = 0; i < width; i += 2) {
      final start = _data.getUint16(starts + i);
      final end = _data.getUint16(ends + i);
      final offset = _data.getUint16(offsets + i);
      for (var character = start; character <= end; character++) {
        if (character == 0xFFFF) continue;
        final glyph = offset == 0
            ? (character + _data.getUint16(deltas + i)) & 0xFFFF
            : _data.getUint16(offsets + i + offset + (character - start) * 2);
        if (glyph != 0) yield character;
      }
    }
  }

  Iterable<int> _groups(int subtable) sync* {
    final count = _data.getUint32(subtable + 12);
    for (var i = 0; i < count; i++) {
      final group = subtable + 16 + i * 12;
      final end = _data.getUint32(group + 4);
      for (var c = _data.getUint32(group); c <= end; c++) {
        yield c;
      }
    }
  }
}
