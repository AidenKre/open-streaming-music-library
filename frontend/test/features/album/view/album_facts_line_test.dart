import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/view/album_facts_line.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show linesOf, pumpPiece;

void main() {
  setUpAll(loadAppFonts);

  _fitTests();
  _longFactTests();
  _spokenTests();
}

const _facts = ['2019', '11 tracks', '41 min', 'FLAC', '44.1 kHz'];

/// What the line shows for each number of [_facts] that fits, from none.
const _shown = [
  '',
  '2019',
  '2019 · 11 tracks',
  '2019 · 11 tracks · 41 min',
  '2019 · 11 tracks · 41 min · FLAC',
  '2019 · 11 tracks · 41 min · FLAC · 44.1 kHz',
];

final _line = find.byType(AlbumFactsLine);

/// The text in a line [width] pixels wide and how wide its letters are.
Future<({String text, double width})> _show(
  WidgetTester tester,
  double width, {
  double textScale = 1,
}) async {
  await pumpPiece(
    tester,
    const AlbumFactsLine(_facts),
    width: width,
    textScale: textScale,
  );
  expect(tester.takeException(), isNull);
  final line = linesOf(tester, _line).single;
  return (text: line.text, width: line.rect.width);
}

void _fitTests() {
  for (final textScale in [1.0, 1.3]) {
    testWidgets('a line of facts holds as many whole ones as its width has '
        'room for, with the text at $textScale', (tester) async {
      final whole = await _show(tester, 2000, textScale: textScale);
      expect(whole.text, _shown.last);

      final widths = <String, double>{};
      for (final count in [5, 4, 3, 2]) {
        final all = _shown[count];
        final width = count == 5 ? whole.width : widths[all]!;
        // A pixel more than the letters have holds them, a pixel less does not.
        expect(
          (await _show(tester, width + 1, textScale: textScale)).text,
          all,
        );
        final less = await _show(tester, width - 1, textScale: textScale);
        expect(less.text, _shown[count - 1]);
        widths[less.text] = less.width;
      }
    });
  }

  testWidgets('at no width does a line of facts end within a fact', (
    tester,
  ) async {
    final first = (await _show(tester, 2000)).width / _shown.last.length * 4;
    for (var width = first.ceilToDouble() + 1; width < 420; width += 7) {
      final shown = await _show(tester, width);
      expect(_shown, contains(shown.text), reason: '$width pixels');
      expect(shown.width, lessThanOrEqualTo(width + 0.1));
    }
  });
}

void _longFactTests() {
  testWidgets('a first fact that is too long by itself is cut, on one line', (
    tester,
  ) async {
    await pumpPiece(tester, const AlbumFactsLine(['2019']));
    final height = tester.getSize(_line).height;

    await pumpPiece(
      tester,
      const AlbumFactsLine(['11 tracks from two discs', 'FLAC']),
      width: 100,
    );
    expect(tester.takeException(), isNull);
    expect(tester.getSize(_line).height, height);
    final shown = linesOf(tester, _line).single;
    expect('11 tracks from two discs', startsWith(shown.text));
    expect(shown.rect.right, lessThanOrEqualTo(100.1));
  });
}

void _spokenTests() {
  testWidgets('a screen reader hears the facts too that are not shown', (
    tester,
  ) async {
    await pumpPiece(tester, const AlbumFactsLine(_facts), width: 150);

    expect(linesOf(tester, _line).single.text, '2019 · 11 tracks');
    final spoken = spokenLabels(tester).join('\n');
    for (final fact in _facts) {
      expect(spoken, contains(fact));
    }
  });

  testWidgets('a line without facts takes no room and says nothing', (
    tester,
  ) async {
    await pumpPiece(tester, const AlbumFactsLine([]), width: 150);

    expect(tester.getSize(_line).height, 0);
    expect(spokenLabels(tester), isEmpty);
  });
}
