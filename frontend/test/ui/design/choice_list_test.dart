import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/choice_list.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'choosing.dart';
import 'print_piece.dart';

final _list = find.byType(ChoiceList<String>);

Widget _choices(String? chosen, [ValueChanged<String>? onChosen]) => SizedBox(
  width: 290,
  child: ChoiceList<String>(
    choices: const [
      Choice('session', title: 'This session only', detail: 'Until a restart.'),
      Choice(
        'default',
        title: 'Set as default',
        detail: 'Kept after restarts.',
      ),
      Choice('ask', title: 'Ask', detail: 'Each time.', mark: 'In use'),
    ],
    chosen: chosen,
    onChosen: onChosen ?? (_) {},
  ),
);

void main() {
  setUpAll(loadAppFonts);

  _arrowTests();
  _inkTests();
  _sizeTests();
}

void _arrowTests() {
  testWidgets('the arrow keys move the focus from choice to choice, stop at '
      'both ends and choose nothing', (tester) async {
    const first = 'This session only\nUntil a restart.';
    const middle = 'Set as default\nKept after restarts.';
    const last = 'Ask\nEach time.\nIn use';
    final reports = await showChooser(tester, chosen: 'ask', make: _choices);

    expect(spokenLabels(tester), [first, middle, last]);
    expect(spokenNode(middle), isSemantics(value: '2 of 3'));

    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(focusedLabel(tester), first);
    for (final (key, focused) in const [
      (LogicalKeyboardKey.arrowUp, first),
      (LogicalKeyboardKey.arrowDown, middle),
      (LogicalKeyboardKey.arrowDown, last),
      (LogicalKeyboardKey.arrowDown, last),
      (LogicalKeyboardKey.arrowUp, middle),
    ]) {
      await pressKey(tester, key);
      expect(focusedLabel(tester), focused, reason: key.keyLabel);
    }
    expect(reports, isEmpty);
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
  testWidgets('the chosen one is ticked on a slab, in the inks of a slab', (
    tester,
  ) async {
    Color ink(OsmlColor token) => OsmlTokens.dark.color(token);
    for (final (chosen, count, lastInk, markInk) in const [
      (null, 0, OsmlColor.text, OsmlColor.firstInk),
      ('ask', 1, OsmlColor.textInverse, OsmlColor.textInverse),
    ]) {
      await pumpPiece(tester, _choices(chosen), width: 390);

      final reason = 'chosen: $chosen';
      expect(find.byType(Slab), findsNWidgets(count), reason: reason);
      expect(
        tester.widgetList<Box>(find.byType(Box)).map((box) => box.color),
        List.filled(3 - count, OsmlColor.borderStrong),
        reason: 'the frames, $reason',
      );
      final typed = typedIn(tester, _list);
      expect('√'.allMatches(typed).length, count, reason: reason);
      final inks = _inksIn(tester);
      expect(inks['This session only'], ink(.text), reason: reason);
      expect(inks['Until a restart.'], ink(.textMuted), reason: reason);
      expect(inks['Ask'], ink(lastInk), reason: reason);
      expect(inks['IN USE'], ink(markInk), reason: reason);
    }
  });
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
