import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/choice_list.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'choosing.dart';
import 'print_piece.dart';

final _list = find.byType(ChoiceList<String>);

const _reason = 'Unavailable while offline.';

/// The second of the three cannot be chosen.
Widget _choices(String? chosen, [ValueChanged<String>? onChosen]) => SizedBox(
  width: 290,
  child: ChoiceList<String>(
    choices: const [
      Choice('session', title: 'This session only', detail: 'Until a restart.'),
      Choice(
        'default',
        title: 'Set as default',
        detail: 'Kept after restarts.',
        disabledBecause: _reason,
      ),
      Choice('ask', title: 'Ask', detail: 'Each time.', mark: 'In use'),
    ],
    chosen: chosen,
    onChosen: onChosen ?? (_) {},
  ),
);

void main() {
  setUpAll(loadAppFonts);

  _disabledTests();
  _inkTests();
  _sizeTests();
}

void _disabledTests() {
  testWidgets('a disabled choice says why, reports no press, is passed over by '
      'the arrow keys and still counts as one of the list', (tester) async {
    const first = 'This session only\nUntil a restart.';
    const disabled = 'Set as default\nKept after restarts.\n$_reason';
    const last = 'Ask\nEach time.\nIn use';
    final reports = await showChooser(tester, chosen: 'ask', make: _choices);

    expect(spokenLabels(tester), [first, disabled, last]);
    expect(
      spokenNode(disabled),
      isSemantics(
        value: '2 of 3',
        hasEnabledState: true,
        isEnabled: false,
        isChecked: false,
        hasTapAction: false,
      ),
    );
    expect(spokenNode(last), isSemantics(value: '3 of 3', isEnabled: true));

    await tester.tap(targetNamed(disabled));
    await tester.pump();
    expect(reports, isEmpty);

    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(focusedLabel(tester), first);
    await pressKey(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedLabel(tester), last);
    await pressKey(tester, LogicalKeyboardKey.arrowUp);
    expect(focusedLabel(tester), first);
  });
}

/// The ink of every text in the list, by what is typed.
Map<String, Color?> _inksIn(WidgetTester tester) => {
  for (final text in tester.widgetList<RichText>(
    find.descendant(of: _list, matching: find.byType(RichText)),
  ))
    text.text.toPlainText(includeSemanticsLabels: false):
        text.text.style!.color,
};

void _inkTests() {
  testWidgets(
    'the chosen one is ticked on a slab, a disabled one is muted with '
    'its reason in the warning ink, also when it is the chosen one',
    (tester) async {
      Color ink(OsmlColor token) => OsmlTokens.dark.color(token);
      for (final (chosen, slabs, ticks, lastInk, markInk) in const [
        (null, 0, 0, OsmlColor.text, OsmlColor.firstInk),
        ('ask', 1, 1, OsmlColor.textInverse, OsmlColor.textInverse),
        ('default', 0, 1, OsmlColor.text, OsmlColor.firstInk),
      ]) {
        await pumpPiece(tester, _choices(chosen), width: 390);

        final reason = 'chosen: $chosen';
        expect(find.byType(Slab), findsNWidgets(slabs), reason: reason);
        final typed = typedIn(tester, _list);
        expect('√'.allMatches(typed).length, ticks, reason: reason);
        final inks = _inksIn(tester);
        expect(inks['This session only'], ink(.text), reason: reason);
        expect(inks['Until a restart.'], ink(.textMuted), reason: reason);
        expect(inks['Set as default'], ink(.textMuted), reason: reason);
        expect(inks['Kept after restarts.'], ink(.textMuted), reason: reason);
        expect(inks[_reason], ink(.warning), reason: reason);
        expect(inks['Ask'], ink(lastInk), reason: reason);
        expect(inks['IN USE'], ink(markInk), reason: reason);
      }
    },
  );
}

void _sizeTests() {
  testWidgets('a choice grows with its words, which stay inside it and clear '
      'of the mark', (tester) async {
    const title = 'The quality that is set in Settings';
    for (final textScale in [1.0, 1.3, 2.0]) {
      await pumpPiece(
        tester,
        SizedBox(
          width: 290,
          child: ChoiceList<String>(
            choices: const [
              Choice(
                'long',
                title: title,
                detail: 'AAC · about 144 MB an hour, more for a long track',
                mark: 'Default',
              ),
              Choice('short', title: '128 kbps', detail: 'AAC'),
            ],
            chosen: 'long',
            onChosen: (_) {},
          ),
        ),
        width: 390,
        textScale: textScale,
      );

      final reason = 'at $textScale';
      expect(tester.takeException(), isNull, reason: reason);
      final lines = linesOf(tester, _list);
      final mark = lines.singleWhere((line) => line.text == 'DEFAULT').rect;
      final next = lines.singleWhere((line) => line.text == '128 kbps').rect;
      final words = [
        for (final (:text, :rect) in lines)
          if (rect.bottom < next.top && text != 'DEFAULT' && text != '√') rect,
      ];
      // Two lines of the title and two of the detail, at the least.
      expect(words.length, greaterThanOrEqualTo(4), reason: reason);
      expect(mark.right, lessThanOrEqualTo(290 - 14), reason: reason);
      for (final line in words) {
        expect(line.left, closeTo(54, 0.5), reason: reason);
        expect(line.right, lessThanOrEqualTo(290), reason: reason);
        expect(line.overlaps(mark), isFalse, reason: reason);
      }

      final slab = tester.getRect(find.byType(Slab));
      final top = tester.getTopLeft(_list).dy;
      expect(slab.height, greaterThan(48 + 30), reason: reason);
      expect(
        words.last.bottom,
        lessThanOrEqualTo(slab.bottom - top),
        reason: reason,
      );
      // The next one begins 6 pixels lower, its title 5 below its top.
      expect(next.top, closeTo(slab.bottom - top + 6 + 5, 4), reason: reason);
    }
  });
}
