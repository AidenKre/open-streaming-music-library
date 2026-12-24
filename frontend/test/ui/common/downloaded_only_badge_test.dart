import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/downloaded_only_badge.dart';
import 'package:frontend/ui/design/cut_paper.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import '../design/print_piece.dart';

const _words = 'Showing downloaded only';

final _badge = find.byType(DownloadedOnlyBadge);
final _paper = find.descendant(
  of: _badge,
  matching: find.byWidgetPredicate(
    (part) => part is CustomPaint && part.painter is CutPaperPainter,
  ),
);

void main() {
  setUpAll(loadAppFonts);

  _wordTests();
  _roomTests();
}

void _wordTests() {
  testWidgets('the badge says that only downloads are shown, once and with '
      'nothing to press', (tester) async {
    await pumpPiece(tester, const DownloadedOnlyBadge(), width: 354);

    expect(typedIn(tester, _badge), 'v_Showingdownloadedonly');
    expect(spokenLabels(tester), [_words]);
    expect(
      spokenNode(_words),
      isSemantics(
        hasTapAction: false,
        isButton: false,
        hasCheckedState: false,
        isFocusable: false,
      ),
    );
  });
}

void _roomTests() {
  testWidgets('the badge is as wide as its words, which go on in more lines '
      'where there is less room', (tester) async {
    await pumpPiece(tester, const DownloadedOnlyBadge(), width: 354);
    final inOneLine = tester.getSize(_badge);
    expect(inOneLine.width, lessThan(300));
    expect([
      for (final line in linesOf(tester, _badge)) line.text,
    ], contains(_words));

    await pumpPiece(
      tester,
      const SizedBox(width: 354, child: DownloadedOnlyBadge()),
      width: 354,
    );
    expect(tester.getSize(_paper), inOneLine);
    expect(tester.getTopLeft(_paper), tester.getTopLeft(_badge));

    await pumpPiece(tester, const DownloadedOnlyBadge(), width: 140);
    final inLines = tester.getSize(_badge);
    expect(tester.takeException(), isNull);
    expect(inLines.width, lessThanOrEqualTo(140));
    expect(inLines.height, greaterThan(inOneLine.height));
    expect(_wordsShown(tester), contains(_words));
    for (final (:text, :rect) in linesOf(tester, _badge)) {
      final badge = (Offset.zero & inLines).inflate(0.1);
      expect(badge.expandToInclude(rect), badge, reason: text);
    }

    final [sign, first, second, ...] = linesOf(tester, _badge);
    expect(sign.text, 'v_');
    expect(sign.rect.center.dy, closeTo(first.rect.center.dy, 3));
    expect(sign.rect.bottom, lessThan(second.rect.center.dy));
  });

  testWidgets('the badge grows with the text, up to 130%', (tester) async {
    final sizes = <double, Size>{};
    for (final scale in [1.0, 1.3, 2.0]) {
      await pumpPiece(
        tester,
        const DownloadedOnlyBadge(),
        width: 354,
        textScale: scale,
      );
      sizes[scale] = tester.getSize(_badge);
    }

    expect(sizes[1.3]!.width, greaterThan(sizes[1.0]!.width * 1.15));
    expect(sizes[2.0], sizes[1.3]);
  });
}

/// The lines that can be read, the cut parts left out.
String _wordsShown(WidgetTester tester) =>
    linesOf(tester, _badge).map((line) => line.text).join(' ');
