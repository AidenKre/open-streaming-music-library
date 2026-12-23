import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/app_mark.dart';

import '../../helpers/app_fonts.dart';
import 'print_piece.dart';

const _mark = AppMark(lettering: 'north radio', label: 'The North Radio');

bool _letters(int red, int green, int blue) => green > 200;

final _found = find.byType(AppMark);

void main() {
  setUpAll(loadAppFonts);

  _semanticsTests();
  _letteringTests();
}

void _semanticsTests() {
  testWidgets('a screen reader reads the label of the mark once and not its '
      'lettering', (tester) async {
    final handle = tester.ensureSemantics();

    await pumpPiece(tester, _mark);

    expect(tester.semantics.simulatedAccessibilityTraversal(), [
      isSemantics(label: 'The North Radio'),
    ]);
    handle.dispose();
  });
}

void _letteringTests() {
  testWidgets(
    'the mark is its lettering as written, laid out and painted at 74% of '
    'the font\'s width and at most 130% of its size',
    (tester) async {
      for (final (scale, width) in [(1.0, 107.4), (1.3, 139.7), (2.0, 139.7)]) {
        await pumpPiece(tester, _mark, textScale: scale, tokens: plainInks);

        final line = linesOf(tester, _found).single;
        expect(line.text, 'north radio');
        expect(line.rect.width, closeTo(width, 0.1));
        expect(tester.getSize(_found).width, closeTo(width, 0.1));
        final painted = (await paintingOf(tester)).boundsOf(_letters)!;
        expect(painted.right, closeTo(width, 3), reason: '$scale');
      }
    },
  );

  testWidgets('the mark stays in one line where it does not fit', (
    tester,
  ) async {
    await pumpPiece(tester, _mark);
    final height = tester.getSize(_found).height;

    await pumpPiece(tester, _mark, width: 80);

    expect(linesOf(tester, _found), hasLength(1));
    final cut = tester.getSize(_found);
    expect(cut.width, closeTo(80, 0.1));
    expect(cut.height, height);
  });
}
