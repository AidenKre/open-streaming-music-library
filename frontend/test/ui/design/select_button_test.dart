import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/select_button.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'print_piece.dart';

final _button = find.byType(SelectButton);

void main() {
  setUpAll(loadAppFonts);

  _pressTests();
  _widthTests();
}

void _pressTests() {
  testWidgets('Select turns into Cancel while selecting, and each reports its '
      'press unless it is off', (tester) async {
    for (final (isSelecting, label, typed) in [
      (false, 'Select', '[]SELECT'),
      (true, 'Cancel', 'xCANCEL'),
    ]) {
      for (final enabled in [true, false]) {
        var taps = 0;
        await showPressables(tester, [
          SelectButton(
            isSelecting: isSelecting,
            enabled: enabled,
            onTap: () => taps++,
          ),
        ]);

        final reason = '$label, enabled $enabled';
        expect(spokenLabels(tester), [label], reason: reason);
        expect(typedIn(tester, _button), typed, reason: reason);
        await tester.tap(_button);
        await pressKey(tester, LogicalKeyboardKey.tab);
        await pressKey(tester, LogicalKeyboardKey.space);
        expect(taps, enabled ? 2 : 0, reason: reason);
      }
    }
  });
}

void _widthTests() {
  testWidgets('Cancel is as wide as Select, on both layouts and at both text '
      'sizes', (tester) async {
    for (final (page, textScale, drawnWidth) in [
      (390.0, 1.0, 100.0),
      (390.0, 1.3, null),
      (1280.0, 1.0, 106.0),
      (1280.0, 1.3, null),
    ]) {
      Future<Size> sizeOf({required bool isSelecting}) async {
        await pumpPiece(
          tester,
          OsmlLayoutBuilder(
            builder: (_, _) => Align(
              alignment: Alignment.topLeft,
              child: SelectButton(isSelecting: isSelecting, onTap: () {}),
            ),
          ),
          width: page,
          textScale: textScale,
        );
        return tester.getSize(_button);
      }

      final select = await sizeOf(isSelecting: false);
      final cancel = await sizeOf(isSelecting: true);
      final reason = 'at $page and $textScale';
      expect(cancel.width, closeTo(select.width, 0.1), reason: reason);
      expect(cancel.height, select.height, reason: reason);
      if (drawnWidth != null) {
        expect(select.width, closeTo(drawnWidth, 4), reason: reason);
      }
    }
  });
}
