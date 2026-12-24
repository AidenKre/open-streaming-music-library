import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/character_masks.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/new_images.dart';

final _characters = <InkCharacter>{('.', 300), ('@', 800), ('|', 600)};

void main() {
  setUpAll(loadAppFonts);

  _keptTests();
  _drawingTests();
}

KeptMasks _kept() {
  final kept = KeptMasks(_characters);
  addTearDown(kept.dispose);
  return kept;
}

Future<void> _reportChangedFonts() => TestDefaultBinaryMessengerBinding
    .instance
    .defaultBinaryMessenger
    .handlePlatformMessage(
      SystemChannels.system.name,
      SystemChannels.system.codec.encodeMessage({'type': 'fontsChange'}),
      null,
    );

void _keptTests() {
  test('the masks of a type size are drawn once, also when they are wanted '
      'again before they are there, and anew after the fonts change', () async {
    final kept = _kept();
    final made = countNewImages();

    final both = await Future.wait([kept.of(12), kept.of(12)]);
    expect(both.last, same(both.first));
    expect(await kept.of(12), same(both.first));
    expect(made(), 1);

    final larger = await kept.of(20);
    expect(made(), 2);
    expect(larger.height, greaterThan(both.first.height));

    await _reportChangedFonts();
    expect(await kept.of(12), isNot(same(both.first)));
    expect(made(), 3);
  });
}

/// The ink in each column and in each row of the mask of [character].
({List<int> columns, List<int> rows}) _inkOf(
  CharacterMasks masks,
  InkCharacter character,
) {
  final columns = List.filled(masks.width, 0);
  final rows = List.filled(masks.height, 0);
  final start = masks.startOf(character);
  for (var y = 0; y < masks.height; y++) {
    for (var x = 0; x < masks.width; x++) {
      final ink = masks.ink[start + y * masks.width + x];
      columns[x] += ink;
      rows[y] += ink;
    }
  }
  return (columns: columns, rows: rows);
}

int _sum(Iterable<int> ink) => ink.fold(0, (sum, part) => sum + part);

void _drawingTests() {
  test('each mask holds its own character, whole and in its middle', () async {
    final masks = await _kept().of(24);

    final dot = _inkOf(masks, const ('.', 300));
    final at = _inkOf(masks, const ('@', 800));
    final bar = _inkOf(masks, const ('|', 600));

    expect(_sum(dot.rows), greaterThan(0));
    expect(_sum(at.rows), greaterThan(10 * _sum(dot.rows)));
    // The bar is upright: nearly all of it is in the four columns of the
    // middle, and it takes most of the rows.
    final middle = masks.width ~/ 2;
    expect(
      _sum(bar.columns.sublist(middle - 2, middle + 2)),
      greaterThan(0.9 * _sum(bar.columns)),
    );
    expect(bar.rows.where((ink) => ink > 0).length, greaterThan(18));
    // The dot stands low.
    expect(_sum(dot.rows.skip(masks.height ~/ 2)), _sum(dot.rows));
    for (final ink in [dot, at, bar]) {
      expect(ink.columns.first + ink.columns.last, 0);
      expect(ink.rows.first + ink.rows.last, 0);
    }
  });
}
