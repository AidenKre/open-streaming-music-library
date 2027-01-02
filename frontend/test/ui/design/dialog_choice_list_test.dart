import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/torn_sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart' show named;
import 'panel_stage.dart';
import 'print_piece.dart';

/// The dialog of a list that one entry is picked from, beside the one of a
/// question.
void main() {
  setUpAll(loadAppFonts);

  _placeTests();
  _loneButtonTests();
  _scrollTests();
  _kindTests();
  _spokenTests();
}

Rect _paper(WidgetTester tester) => tester.getRect(find.byType(TornSheet));

const _content = ValueKey('content');

final _drawnCancel = find.byKey(const ValueKey('drawing of Cancel'));

Widget _dialog(
  PanelStage stage, {
  DialogKind kind = .choiceList,
  double height = 316,
  double buttonWidth = 90,
  Widget? remark,
}) => Dialog(
  name: 'Download quality',
  kind: kind,
  remark: remark,
  buttons: [stage.part('Cancel', size: Size(buttonWidth, 44))],
  child: SizedBox(
    key: _content,
    width: double.infinity,
    height: height,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [stage.part('top'), stage.part('end')],
    ),
  ),
);

void _placeTests() {
  testWidgets('the sheet of a choice leaves 16 pixels at each side of a phone, '
      'with its second print at the right, and is 420 wide in the middle of a '
      'wider window', (tester) async {
    for (final (window, left, right) in const [
      (390.0, 16.0, 358.0),
      (599.0, 16.0, 567.0),
      (600.0, 90.0, 510.0),
      (1280.0, 430.0, 850.0),
    ]) {
      final stage = PanelStage(tester);
      await stage.show(window: Size(window, 800), heights: wideBar);
      await stage.open((_) => _dialog(stage));

      final paper = _paper(tester);
      expect((paper.left, paper.right), (left, right), reason: '$window');
      // As with every dialog, in the middle of the 738 pixels above the bar.
      expect(paper.center.dy, closeTo(369, 0.6), reason: '$window');
      await goBack(tester);
    }
  });

  // As the approved lists have it, measured from the sides and the bottom edge
  // of the paper.
  for (final (size, window, bar, margin, cancel, below) in const [
    ('a phone', compactWindow, compactBar, 26.0, Size(160, 48), 20.0),
    ('a wide window', wideWindow, wideBar, 36.0, Size(210, 48), 22.0),
  ]) {
    testWidgets('on $size the content of a choice stands $margin pixels inside '
        'its sides, 14 above the button', (tester) async {
      final stage = PanelStage(tester);
      await stage.show(window: window, heights: bar);
      await stage.open((_) => _dialog(stage));

      final paper = _paper(tester);
      final content = tester.getRect(find.byKey(_content));
      final button = tester.getRect(_drawnCancel);
      expect(content.left - paper.left, closeTo(margin, 0.1));
      expect(paper.right - content.right, closeTo(margin, 0.1));
      expect(button.top - content.bottom, closeTo(14, 0.1));
      expect(button.size, cancel);
      expect(button.center.dx, closeTo(paper.center.dx, 0.1));
      expect(paper.bottom - button.bottom, closeTo(below, 0.1));
    });
  }

  testWidgets('a remark of a choice stands 16 pixels below its content and 14 '
      'above the button', (tester) async {
    const remark = ValueKey('remark');
    final stage = PanelStage(tester);
    await stage.show();
    await stage.open(
      (_) => _dialog(stage, remark: const SizedBox(key: remark, height: 30)),
    );

    final place = tester.getRect(find.byKey(remark));
    final content = tester.getRect(find.byKey(_content));
    expect(place.top - content.bottom, closeTo(16, 0.1));
    expect(tester.getRect(_drawnCancel).top - place.bottom, closeTo(14, 0.1));
  });
}

void _loneButtonTests() {
  testWidgets('the button of a choice is wider where it needs that, up to the '
      'whole line', (tester) async {
    for (final (window, bar, line) in const [
      (compactWindow, compactBar, 290.0),
      (wideWindow, wideBar, 348.0),
    ]) {
      for (final (needed, width) in [(250.0, 250.0), (900.0, line)]) {
        final stage = PanelStage(tester);
        await stage.show(window: window, heights: bar);
        await stage.open((_) => _dialog(stage, buttonWidth: needed));

        final button = tester.getRect(_drawnCancel);
        final reason = '$needed in $window';
        expect(button.width, closeTo(width, 0.1), reason: reason);
        expect(
          button.center.dx,
          closeTo(_paper(tester).center.dx, 0.1),
          reason: reason,
        );
        await goBack(tester);
      }
    }
  });
}

void _scrollTests() {
  testWidgets('a long choice scrolls inside the lines of its sheet, and its '
      'button stays', (tester) async {
    for (final (window, bar) in const [
      (compactWindow, compactBar),
      (wideWindow, wideBar),
    ]) {
      final stage = PanelStage(tester);
      await stage.show(window: window, heights: bar);
      await stage.open((_) => _dialog(stage, height: 3000));

      final paper = _paper(tester);
      final button = tester.getRect(_drawnCancel);
      expect(paper.top, closeTo(24, 0.1), reason: '$window');
      expect(
        paper.bottom,
        closeTo(window.height - bar.bar - 24, 0.1),
        reason: '$window',
      );

      final scrolled = tester.getRect(find.byType(SingleChildScrollView));
      // The marks of the inner line reach 4 pixels below their middle.
      expect(
        scrolled.top - paper.top,
        greaterThanOrEqualTo(12 + 4),
        reason: '$window',
      );
      expect(
        scrolled.left - paper.left,
        greaterThanOrEqualTo(13),
        reason: '$window',
      );
      expect(
        paper.right - scrolled.right,
        greaterThanOrEqualTo(13),
        reason: '$window',
      );
      expect(scrolled.bottom, lessThan(button.top - 5.9), reason: '$window');

      await tester.drag(named('top'), const Offset(0, -4000));
      await tester.pumpAndSettle();
      expect(named('end').hitTestable(), findsOneWidget, reason: '$window');
      expect(tester.getRect(_drawnCancel), button, reason: '$window');
      expect(
        button.top - tester.getRect(find.byKey(_content)).bottom,
        closeTo(14, 0.1),
        reason: '$window',
      );
      await goBack(tester);
    }
  });
}

/// The two dialogs that keep the plain sheet, and the choice.
final _dialogs = <String, Dialog>{
  'deletion': const Dialog(
    name: 'Delete',
    isDestructive: true,
    buttons: [SizedBox(width: 90), SizedBox(width: 90)],
    child: SizedBox(height: 80),
  ),
  'one button': const Dialog(
    name: 'Reset',
    buttons: [SizedBox(key: _content, width: 90)],
    child: SizedBox(height: 80),
  ),
  'choice': const Dialog(
    name: 'Quality',
    kind: .choiceList,
    buttons: [SizedBox(key: _content, width: 90)],
    child: SizedBox(height: 80),
  ),
};

void _kindTests() {
  for (final (size, room, plainWidth, linedWidth, linedButton) in const [
    ('a phone', 390.0, 358.0, 342.0, 160.0),
    ('a wide window', 640.0, 440.0, 420.0, 210.0),
  ]) {
    testWidgets('on $size only a choice has the lines, the second print and '
        'the sizes of one; a deletion and a question with one button have the '
        'plain sheet', (tester) async {
      for (final MapEntry(key: name, value: dialog) in _dialogs.entries) {
        final isChoice = dialog.kind == .choiceList;
        await pumpPiece(
          tester,
          KeyedSubtree(key: UniqueKey(), child: dialog),
          width: room,
          tokens: plainInks,
        );
        final painting = await paintingOf(tester);
        final paper = _paper(tester).translate(-pieceMargin, -pieceMargin);

        expect(paper.width, isChoice ? linedWidth : plainWidth, reason: name);
        if (dialog.buttons.length == 1) {
          expect(
            tester.getSize(find.byKey(_content)).width,
            isChoice ? linedButton : 180,
            reason: name,
          );
        }

        // Down the left side, below the tape and above the torn edge.
        final side = Rect.fromLTRB(
          paper.left - 2,
          50,
          paper.left + 17,
          paper.bottom - 20,
        );
        final lines = [
          painting.boundsOf(yellowInk, within: side),
          painting.boundsOf(cyanInk, within: side),
        ];
        expect(
          lines,
          everyElement(isChoice ? isNotNull : isNull),
          reason: name,
        );

        final beside = Rect.fromLTRB(paper.right + 2, 60, 700, paper.bottom);
        final second = painting.boundsOf(redInk, within: beside);
        expect(second != null, isChoice, reason: name);
        expect(
          painting.boundsOf(blueInk, within: beside)!.right - paper.right,
          closeTo(isChoice ? 10 : 7, 1.4),
          reason: name,
        );
      }
    });
  }
}

void _spokenTests() {
  testWidgets('a screen reader finds on the sheet of a choice what it finds on '
      'that of a question, and nothing of the lines', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();

    for (final kind in DialogKind.values) {
      await stage.open((_) => _dialog(stage, kind: kind));
      expect(spokenOnOpening(), 'Download quality', reason: kind.name);
      expect(
        find.semantics
            .descendant(
              of: find.semantics.byPredicate(
                (node) => node.getSemanticsData().flagsCollection.namesRoute,
              ),
              matching: find.semantics.byPredicate(
                (node) => node.label.isNotEmpty,
              ),
            )
            .evaluate()
            .map((node) => node.label),
        unorderedEquals(['Download quality', 'top', 'end', 'Cancel']),
        reason: kind.name,
      );
      await goBack(tester);
    }
  });
}
