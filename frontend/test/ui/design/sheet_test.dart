import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/torn_sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import 'panel_stage.dart';
import 'print_piece.dart';

void main() {
  setUpAll(loadAppFonts);

  _widthTests();
  _bottomPlaceTests();
  _heightTests();
  _aboveButtonsTests();
  _sliverTests();
  _buttonTests();
  _nameTests();
  _pressTests();
  _paperTests();
}

Rect _paper(WidgetTester tester) => tester.getRect(find.byType(TornSheet));

const _line = SizedBox(height: 40, width: double.infinity);

void _widthTests() {
  testWidgets('a centred sheet leaves 10 pixels at each side of a phone, and '
      'has the width it is given on a wider window', (tester) async {
    for (final (window, width, expected) in const [
      (390.0, SheetWidth.narrow, 370.0),
      (390.0, SheetWidth.wide, 370.0),
      (599.0, SheetWidth.narrow, 579.0),
      (600.0, SheetWidth.narrow, 440.0),
      (1280.0, SheetWidth.narrow, 440.0),
      (1280.0, SheetWidth.medium, 550.0),
      (1280.0, SheetWidth.wide, 740.0),
    ]) {
      final stage = PanelStage(tester);
      await stage.show(window: Size(window, 800), heights: wideBar);
      await stage.open((_) => Sheet(name: 'Reset', width: width, child: _line));

      final paper = _paper(tester);
      final reason = '${width.name} in $window';
      expect(paper.width, expected, reason: reason);
      expect(paper.center.dx, window / 2, reason: reason);
      await goBack(tester);
    }
  });

  testWidgets('a sheet that is wider than the window is as wide as that '
      'allows', (tester) async {
    final stage = PanelStage(tester);
    await stage.show(window: const Size(700, 800), heights: wideBar);

    await stage.open(
      (_) => const Sheet(name: 'Reset', width: .wide, child: _line),
    );

    final paper = _paper(tester);
    expect(paper.width, inInclusiveRange(640, 700));
    expect(paper.left, greaterThanOrEqualTo(0));
    expect(paper.right, lessThanOrEqualTo(700));
  });
}

void _bottomPlaceTests() {
  testWidgets('a sheet from the bottom stands on the tabs, 6 pixels from each '
      'side, with its child as wide as the paper and below the grip', (
    tester,
  ) async {
    final stage = PanelStage(tester);
    await stage.show();
    const child = ValueKey('child');

    await stage.open(
      (_) => const Sheet(
        name: 'Long Division',
        width: .wide,
        child: SizedBox(key: child, height: 300),
      ),
      place: PanelPlace.bottom,
    );

    final paper = _paper(tester);
    expect((paper.left, paper.right, paper.bottom), (6.0, 384.0, 788.0));
    final content = tester.getRect(find.byKey(child));
    expect((content.left, content.right), (6.0, 384.0));
    expect(content.top, paper.top + 30);
    expect(content.bottom, lessThanOrEqualTo(paper.bottom));
  });
}

void _heightTests() {
  for (final (place, highest, highestOverKeyboard) in const [
    // 85% of the 732 pixels above the bar, or of the 788 above the tabs, and
    // of the 461 between the safe area and the keyboard.
    (PanelPlace.centred, 622.2, 391.85),
    (PanelPlace.bottom, 669.8, 391.85),
  ]) {
    testWidgets('a long ${place.name} sheet has 85% of its room, also over the '
        'keyboard; its content scrolls and its buttons stay', (tester) async {
      final stage = PanelStage(tester);
      await stage.show();
      await stage.open(
        (_) => Sheet(
          name: 'Reset',
          buttons: [stage.part('Cancel'), stage.part('Main')],
          child: Column(
            children: [
              stage.part('top'),
              const SizedBox(height: 3000),
              stage.part('end'),
            ],
          ),
        ),
        place: place,
      );
      expect(_paper(tester).height, closeTo(highest, 0.1));

      tester.view
        ..viewInsets = const FakeViewPadding(bottom: 336)
        ..viewPadding = const FakeViewPadding(top: 47, bottom: 34)
        ..padding = const FakeViewPadding(top: 47);
      await tester.pumpAndSettle();
      final paper = _paper(tester);
      expect(paper.height, closeTo(highestOverKeyboard, 0.1));
      expect(paper.top, greaterThanOrEqualTo(47));
      expect(paper.bottom, lessThanOrEqualTo(508));
      final buttons = targetOf(tester, 'Main');
      expect(paper.expandToInclude(buttons), paper);
      expect(named('end').hitTestable(), findsNothing);

      await tester.drag(named('top'), const Offset(0, -4000));
      await tester.pumpAndSettle();
      expect(named('end').hitTestable(), findsOneWidget);
      expect(targetOf(tester, 'end').bottom, lessThan(buttons.top + 0.1));
      expect(targetOf(tester, 'Main'), buttons);
    });
  }

  testWidgets('the printed name scrolls with the content, and a short sheet is '
      'only as high as it needs', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    Future<void> openWith(double height) => stage.open(
      (_) => Sheet(
        name: 'Reset',
        child: SizedBox(height: height, child: stage.part('content')),
      ),
    );

    await openWith(100);
    final short = _paper(tester);
    expect(short.height, lessThan(300));
    expect(short.center.dy, closeTo(366, 0.1));
    await goBack(tester);

    await openWith(3000);
    final before = tester.getRect(find.byType(Display)).top;
    await tester.dragFrom(_paper(tester).center, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(Display)).top, lessThan(before - 150));
  });
}

void _aboveButtonsTests() {
  for (final place in PanelPlace.values) {
    testWidgets('the room above the buttons of a ${place.name} sheet stays '
        'free while its content scrolls', (tester) async {
      final stage = PanelStage(tester);
      await stage.show();
      for (final height in const [40.0, 3000.0]) {
        await stage.open(
          (_) => Sheet(
            name: 'Reset',
            aboveButtons: 40,
            buttons: [stage.part('Main')],
            child: SizedBox(key: const ValueKey('content'), height: height),
          ),
          place: place,
        );
        final scrolled = tester.getRect(find.byType(Scrollable).last);
        expect(
          targetOf(tester, 'Main').top - scrolled.bottom,
          closeTo(40, 0.1),
          reason: '$height high',
        );
        await goBack(tester);
      }
    });
  }
}

void _sliverTests() {
  for (final place in PanelPlace.values) {
    testWidgets('a ${place.name} sheet with a sliver is as high as its rows, '
        'and builds only those in view of a long list', (tester) async {
      final stage = PanelStage(tester);
      await stage.show();
      var built = <int>{};
      Future<void> openWith(int count) => stage.open(
        (_) => Sheet.sliver(
          name: 'Reset',
          buttons: [stage.part('Main')],
          sliver: SliverList.builder(
            itemCount: count,
            itemBuilder: (_, index) {
              built.add(index);
              return SizedBox(height: 40, child: Text('Row $index'));
            },
          ),
        ),
        place: place,
      );

      await openWith(2);
      final two = _paper(tester).height;
      await goBack(tester);
      await openWith(4);
      expect(_paper(tester).height, two + 2 * 40);
      await goBack(tester);

      built = {};
      await openWith(1000);
      expect(built.length, lessThan(40));
      expect(targetOf(tester, 'Main').bottom, lessThan(_paper(tester).bottom));
      await tester.dragFrom(_paper(tester).center, const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(find.text('Row 0').hitTestable(), findsNothing);
    });
  }
}

void _buttonTests() {
  testWidgets('two buttons share the width of a phone, the main one at the '
      'right', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await stage.open(
      (_) => Sheet(
        name: 'Upload',
        buttons: [
          stage.part('Cancel', size: const Size(90, 48)),
          stage.part('Main', size: const Size(120, 48)),
        ],
        child: _line,
      ),
    );

    final cancel = targetOf(tester, 'Cancel');
    final main = targetOf(tester, 'Main');
    final paper = _paper(tester);
    expect(main.top, cancel.top);
    expect(main.left, greaterThan(cancel.right));
    expect(main.width, closeTo(cancel.width, 0.1));
    expect(main.width, greaterThan(150));
    expect(paper.right - main.right, closeTo(cancel.left - paper.left, 0.1));
  });

  testWidgets('on a wide window the buttons are as wide as they need and stand '
      'at the right, the main one last', (tester) async {
    final stage = PanelStage(tester);
    await stage.show(window: wideWindow, heights: wideBar);
    await stage.open(
      (_) => Sheet(
        name: 'Upload',
        width: .medium,
        buttons: [
          stage.part('Cancel', size: const Size(90, 48)),
          stage.part('Main', size: const Size(120, 48)),
        ],
        child: const SizedBox(
          key: ValueKey('content'),
          width: double.infinity,
          height: 40,
        ),
      ),
    );

    final cancel = targetOf(tester, 'Cancel');
    final main = targetOf(tester, 'Main');
    expect(main.top, cancel.top);
    expect((cancel.width, main.width), (90.0, 120.0));
    expect(main.left, inInclusiveRange(cancel.right + 8, cancel.right + 20));
    final content = tester.getRect(named('content'));
    expect(main.right, closeTo(content.right, 5));
  });

  testWidgets('buttons that do not fit side by side each have a line, the main '
      'one on top', (tester) async {
    for (final (window, bar, width) in const [
      (compactWindow, compactBar, 160.0),
      (wideWindow, wideBar, 180.0),
    ]) {
      final stage = PanelStage(tester);
      await stage.show(window: window, heights: bar);
      await stage.open(
        (_) => Sheet(
          name: 'Edit conflict',
          buttons: [
            for (final name in ['Later', 'Theirs', 'Mine'])
              stage.part(name, size: Size(width, 48)),
          ],
          child: _line,
        ),
      );

      final [later, theirs, mine] = [
        for (final name in ['Later', 'Theirs', 'Mine']) targetOf(tester, name),
      ];
      expect(mine.bottom, lessThan(theirs.top), reason: '$window');
      expect(theirs.bottom, lessThan(later.top), reason: '$window');
      expect(later.bottom, lessThan(_paper(tester).bottom), reason: '$window');
      await goBack(tester);
    }
  });

  testWidgets('buttons that fit only without the space between them each have '
      'a line', (tester) async {
    final stage = PanelStage(tester);
    await stage.show(window: wideWindow, heights: wideBar);
    await stage.open(
      (_) => Sheet(
        name: 'Upload',
        buttons: [
          // The narrow sheet has 368 pixels for them.
          stage.part('Cancel', size: const Size(180, 48)),
          stage.part('Main', size: const Size(180, 48)),
        ],
        child: _line,
      ),
    );

    expect(
      targetOf(tester, 'Main').bottom,
      lessThan(targetOf(tester, 'Cancel').top),
    );
  });
}

void _nameTests() {
  testWidgets('the name is spoken when a sheet opens, and printed on a centred '
      'one that shows it', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();

    for (final (place, showsName, isPrinted) in const [
      (PanelPlace.centred, true, true),
      (PanelPlace.centred, false, false),
      (PanelPlace.bottom, true, false),
    ]) {
      await stage.open(
        (_) => Sheet(name: 'Pick a year', showsName: showsName, child: _line),
        place: place,
      );

      final reason = '${place.name}, shows its name: $showsName';
      expect(spokenOnOpening(), 'Pick a year', reason: reason);
      expect(
        [for (final it in tester.widgetList<Display>(_titles)) it.text],
        [if (isPrinted) 'Pick a year'],
        reason: reason,
      );
      await goBack(tester);
    }
  });
}

final _titles = find.byType(Display);

void _pressTests() {
  testWidgets('a press on the bare paper leaves the sheet open, one beside it '
      'cancels', (tester) async {
    final stage = PanelStage(tester);
    await stage.show(window: wideWindow, heights: wideBar);
    await stage.open((_) => const Sheet(name: 'Reset', child: _line));
    final paper = _paper(tester);

    await stage.pressAt(paper.bottomLeft + const Offset(12, -8));
    expect(find.byType(Sheet), findsOneWidget);

    await stage.pressAt(paper.centerLeft - const Offset(40, 0));
    expect(find.byType(Sheet), findsNothing);
    expect(stage.answers, [null]);
  });
}

/// [plainInks] with a black scrim.
final _inks = OsmlTokens(
  color: (token) => switch (token) {
    .scrim || .bottomSheetScrim => const Color(0xFF000000),
    _ => plainInks.color(token),
  },
);

void _paperTests() {
  testWidgets('a centred sheet is taped at both upper corners, one from the '
      'bottom at the left one and has a grip', (tester) async {
    final stage = PanelStage(tester);
    await stage.show(tokens: _inks);

    for (final (place, tapedAtRight, hasGrip) in const [
      (PanelPlace.centred, true, false),
      (PanelPlace.bottom, false, true),
    ]) {
      await stage.open(
        (_) => const Sheet(
          name: 'Reset',
          showsName: false,
          child: SizedBox(height: 300),
        ),
        place: place,
      );
      final paper = _paper(tester);
      final picture = await stage.picture();
      Rect? tapeIn(Rect area) =>
          picture.boundsOf(area, (it) => it.r > 0.11 && it.g + it.b < 0.05);

      const aboveCorner = Size(60, 20);
      final aboveLeft = paper.topLeft - const Offset(0, 24) & aboveCorner;
      final aboveRight = paper.topRight - const Offset(60, 24) & aboveCorner;
      expect(tapeIn(aboveLeft), isNotNull, reason: place.name);
      expect(tapeIn(aboveRight) != null, tapedAtRight, reason: place.name);

      final grip = picture.boundsOf(
        Rect.fromCenter(
          center: paper.topCenter + const Offset(0, 14),
          width: 80,
          height: 10,
        ),
        (it) => it.r > 0.5 && it.g > 0.5 && it.b < 0.28,
      );
      expect(grip != null, hasGrip, reason: place.name);
      if (grip != null) {
        expect(grip.width, closeTo(50, 8));
        expect(grip.center.dx, closeTo(195, 2));
      }
      await goBack(tester);
    }
  });
}
