import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_head_line.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import 'print_piece.dart';

void main() {
  setUpAll(loadAppFonts);

  _exitInkTests();
}

void _exitInkTests() {
  for (final exit in PageExit.values) {
    testWidgets(
      '${exit.label} is in the first ink and a strong frame on a wide '
      'page, and muted in a faint one on compact',
      (tester) async {
        for (final (:isWide, :ink, :frame) in [
          (
            isWide: true,
            ink: OsmlColor.firstInk,
            frame: OsmlColor.borderStrong,
          ),
          (isWide: false, ink: OsmlColor.textMuted, frame: OsmlColor.border),
        ]) {
          await pumpPiece(
            tester,
            OsmlLayoutBuilder(
              builder: (_, _) => Align(
                alignment: Alignment.topLeft,
                child: PageExitButton(exit, isWide: isWide, onTap: () {}),
              ),
            ),
            width: isWide ? 1280 : 390,
          );

          final shown = find.byType(PageExitButton);
          final reason = 'wide $isWide';
          expect(
            {for (final style in textStylesIn(tester, shown)) style.color},
            {OsmlTokens.dark.color(ink)},
            reason: reason,
          );
          final box = tester.widget<Box>(
            find.descendant(of: shown, matching: find.byType(Box)),
          );
          expect(box.color, frame, reason: reason);
        }
      },
    );
  }
}
