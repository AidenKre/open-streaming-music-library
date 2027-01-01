import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/image_ledger.dart';
import '../../helpers/mouse.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/pressables.dart';
import 'menu_stage.dart';
import 'panel_stage.dart';
import 'print_piece.dart';

void main() {
  setUpAll(loadAppFonts);

  _placeTests();
  _roomTests();
  _closeTests();
  _scrollTests();
  _leavingPageTests();
  _changeTests();
  _paperTests();
}

/// The paper of a menu at [anchor], which is closed again.
Future<Rect> _paperAt(
  WidgetTester tester,
  MenuStage stage,
  Rect anchor, {
  int rows = 3,
}) async {
  await stage.openMenu(
    [for (var i = 0; i < rows; i++) stage.action('Row $i')],
    anchor: anchor,
    width: .narrow,
  );
  final paper = stage.paper;
  await goBack(tester);
  return paper;
}

void _placeTests() {
  testWidgets('a menu stands below its anchor, above it where there is no room '
      'below, and never less than 8 pixels from an edge', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();
    final height = (await _paperAt(tester, stage, menuButton)).height;
    expect(height, inInclusiveRange(132, 170));

    for (final (what, anchor, left, top) in [
      ('with room', menuButton, 16.0, 214.0),
      ('a point', const Rect.fromLTWH(60, 300, 0, 0), 60.0, 304.0),
      ('at the left edge', const Rect.fromLTWH(-30, 166, 50, 44), 8.0, 214.0),
      (
        'at the right edge',
        const Rect.fromLTWH(340, 166, 40, 44),
        142.0,
        214.0,
      ),
      ('past the top edge', const Rect.fromLTWH(16, -60, 40, 44), 16.0, 8.0),
      (
        'with just enough room below',
        Rect.fromLTWH(16, 792 - height, 40, 40),
        16.0,
        836 - height,
      ),
      (
        'with a pixel too little below',
        Rect.fromLTWH(16, 793 - height, 40, 40),
        16.0,
        789 - 2 * height,
      ),
      (
        'at the bottom edge',
        const Rect.fromLTWH(16, 800, 40, 60),
        16.0,
        796 - height,
      ),
      (
        'with no room below or above',
        const Rect.fromLTWH(16, 20, 40, 800),
        16.0,
        836 - height,
      ),
    ]) {
      final paper = await _paperAt(tester, stage, anchor);
      expect(paper.left, closeTo(left, 0.1), reason: what);
      expect(paper.top, closeTo(top, 0.1), reason: what);
      expect(paper.size, within(distance: 0.1, from: Size(240, height)));
    }
  });

  testWidgets('wherever its anchor is, a menu is wholly on the screen, and '
      'beside the anchor where there is room', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();
    final screen = (Offset.zero & compactWindow).deflate(8).inflate(0.1);

    for (final x in const [-60.0, 0.0, 180.0, 385.0, 420.0]) {
      for (final y in const [-60.0, 0.0, 330.0, 440.0, 790.0, 900.0]) {
        final anchor = Rect.fromLTWH(x, y, 30, 40);
        final paper = await _paperAt(tester, stage, anchor, rows: 8);

        expect(screen.expandToInclude(paper), screen, reason: '$anchor');
        final roomBelow = 836 - anchor.bottom - 4;
        final roomAbove = anchor.top - 4 - 8;
        if (roomBelow >= paper.height || roomAbove >= paper.height) {
          expect(paper.overlaps(anchor), isFalse, reason: '$anchor');
        }
      }
    }
  });
}

void _roomTests() {
  testWidgets('a menu keeps clear of the safe area and the keyboard, also when '
      'they come while it is open', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();
    final rows = [for (var i = 0; i < 3; i++) stage.action('Row $i')];

    tester.view.padding = const FakeViewPadding(left: 20, top: 40, bottom: 30);
    await stage.openMenu(rows, anchor: const Rect.fromLTWH(0, 0, 10, 10));
    expect(stage.paper.topLeft, const Offset(28, 48));
    await goBack(tester);

    await stage.openMenu(rows, anchor: const Rect.fromLTWH(30, 600, 10, 10));
    expect(stage.paper.top, 614);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(stage.paper.bottom, lessThanOrEqualTo(536));
  });

  testWidgets('a menu that does not fit scrolls and stays open meanwhile, and '
      'its last row can be pressed', (tester) async {
    final stage = MenuStage(tester);
    await stage.show(window: const Size(300, 320));
    await stage.openMenu([
      for (var i = 0; i < 12; i++) stage.action('Row $i'),
    ], anchor: const Rect.fromLTWH(16, 100, 40, 40));

    expect(stage.paper, const Rect.fromLTRB(8, 8, 292, 312));
    expect(stage.placeOf('Row 11').dy, greaterThan(312));

    await turnWheel(tester, stage.paper.center, by: 600);
    await tester.pumpAndSettle();
    expect(stage.isOpen, isTrue);
    expect(stage.placeOf('Row 0').dy, lessThan(8));
    expect(stage.placeOf('Row 11').dy, lessThan(312));

    await stage.press('Row 11');
    expect(stage.called, ['Row 11']);
  });
}

void _closeTests() {
  testWidgets('back, Escape, a press outside and the dismiss of a screen '
      'reader close the menu and do nothing else, and the focus is back on '
      'what opened it', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();

    for (final MapEntry(key: way, value: close) in cancels.entries) {
      await stage.openMenu([stage.action('Play'), stage.action('Convert')]);
      expect(stage.isOpen, isTrue, reason: way);
      expect(stage.focused, isNull, reason: way);

      await close(tester);
      await tester.pumpAndSettle();

      expect(stage.isOpen, isFalse, reason: way);
      expect(stage.answers, ['closed'], reason: way);
      expect(stage.focused, 'opener', reason: way);
      stage.answers.clear();
    }
    expect(stage.called, isEmpty);
    expect(stage.parts.reports, isEmpty);
  });

  testWidgets('a press on the bare paper leaves the menu open', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();
    await stage.openMenu([
      const MenuHeader(title: 'Night Drive', subtitle: 'Mira Velde'),
      stage.action('Play'),
    ]);

    await stage.press('Night Drive');
    await stage.pressAt(stage.paper.bottomLeft + const Offset(4, -3));

    expect(stage.isOpen, isTrue);
    expect(stage.called, isEmpty);
    expect(stage.parts.reports, isEmpty);
  });
}

/// All that scrolls a page under a menu, by name.
final _scrolls =
    <String, Future<void> Function(WidgetTester, ScrollController)>{
      'a wheel': (tester, _) => turnWheel(tester, _outside, by: 40),
      'a trackpad': (tester, _) => swipeTrackpad(tester, _outside, by: 80),
      'a finger': (tester, _) =>
          tester.dragFrom(_outside, const Offset(0, -80)),
      'the page itself': (_, page) async => page.jumpTo(120),
    };

/// On the page, beside a menu near its top.
const _outside = Offset(200, 600);

/// Shows a page that scrolls down, with rows and a line of covers that scrolls
/// sideways, and gives what scrolls the page.
Future<ScrollController> _showList(WidgetTester tester, MenuStage stage) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = compactWindow;
  addTearDown(tester.view.reset);
  final page = ScrollController();
  addTearDown(page.dispose);
  await tester.pumpWidget(
    osmlApp(
      OsmlTokens.dark,
      PanelFrame(
        heights: compactBar,
        page: ListView(
          controller: page,
          children: [
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [for (var i = 0; i < 9; i++) stage.part('cover $i')],
              ),
            ),
            for (var i = 0; i < 40; i++) stage.part('row $i'),
          ],
        ),
        bar: const SizedBox(),
      ),
    ),
  );
  return page;
}

void _scrollTests() {
  testWidgets('a menu closes when the page scrolls, whatever scrolls it', (
    tester,
  ) async {
    final stage = MenuStage(tester);
    final page = await _showList(tester, stage);

    for (final from in const ['row 2', 'cover 1']) {
      for (final MapEntry(key: way, value: scroll) in _scrolls.entries) {
        final reason = '$way, from $from';
        page.jumpTo(0);
        await tester.pumpAndSettle();
        await stage.openMenu([stage.action('Play')], from: from);
        expect(stage.isOpen, isTrue, reason: reason);

        await scroll(tester, page);
        await tester.pumpAndSettle();

        expect(stage.isOpen, isFalse, reason: reason);
        expect(stage.answers, ['closed'], reason: reason);
        stage.answers.clear();
      }
    }
    expect(stage.called, isEmpty);
    expect(stage.parts.reports, isEmpty);
  });

  testWidgets('a page that goes on scrolling while the menu fades out closes '
      'it once', (tester) async {
    final stage = MenuStage(tester);
    final page = await _showList(tester, stage);
    await stage.openMenu([stage.action('Play')], from: 'row 2');

    // An animation of the page stands still for as long as the menu is open.
    page.jumpTo(40);
    page
        .animateTo(
          400,
          duration: const Duration(milliseconds: 300),
          curve: Curves.linear,
        )
        .ignore();
    final offsets = <double>{};
    for (var frame = 0; frame < 25; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (stage.isOpen) offsets.add(page.offset);
    }
    await tester.pumpAndSettle();

    expect(offsets.length, greaterThan(3), reason: 'moves during the fade');
    expect(tester.takeException(), isNull);
    expect(stage.isOpen, isFalse);
    expect(stage.answers, ['closed']);
    expect(page.offset, 400);
    expect(stage.called, isEmpty);
  });
}

void _leavingPageTests() {
  for (final (what, leave) in <(String, Future<void> Function(MenuStage))>[
    ('its frame leaves', (stage) => stage.removeFrame()),
    ('its area closes', (stage) async => expect(stage.area.close(), isTrue)),
    (
      'its page is popped',
      (stage) async => Navigator.of(stage.contextOf('album')).pop(),
    ),
  ]) {
    testWidgets('a menu closes when $what, and calls nothing', (tester) async {
      final stage = MenuStage(tester);
      await stage.show();
      final page = PageRouteBuilder<void>(
        pageBuilder: (_, _, _) => Center(child: stage.part('album')),
      );
      Navigator.of(stage.contextOf('opener')).push(page).ignore();
      await tester.pumpAndSettle();
      await stage.openMenu([stage.action('Play')], from: 'album');
      final play = stage.placeOf('Play');
      await pressKey(tester, LogicalKeyboardKey.arrowDown);

      await leave(stage);
      await tester.pumpAndSettle();

      expect(stage.isOpen, isFalse);
      expect(stage.answers, ['closed']);
      await stage.pressAt(play);
      await pressKey(tester, LogicalKeyboardKey.enter);
      expect(stage.called, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}

void _changeTests() {
  testWidgets('an open menu follows its items, keeps the focus on its row '
      'when one comes above it, and loses it when that goes or is turned '
      'off', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();
    final items = ValueNotifier<List<MenuItem>>([
      stage.action('Play'),
      stage.action('Download'),
      stage.action('Convert'),
    ]);
    addTearDown(items.dispose);

    /// Enter calls nothing, as no item has the focus.
    Future<void> expectNoneFocused() async {
      expect(stage.focusedOf(['Play', 'Convert']), isNull);
      await pressKey(tester, LogicalKeyboardKey.enter);
      expect(stage.isOpen, isTrue);
      expect(stage.called, isEmpty);
    }

    await stage.openMenuFrom(
      stage.contextOf('opener'),
      builder: (_) => ValueListenableBuilder(
        valueListenable: items,
        builder: (_, items, _) => Menu(name: 'Night Drive', items: items),
      ),
    );
    await pressKey(tester, LogicalKeyboardKey.arrowDown);
    await pressKey(tester, LogicalKeyboardKey.arrowDown);
    expect(stage.focusedOf(['Play', 'Download', 'Convert']), 'Download');

    items.value = [stage.action('Shuffle'), ...items.value];
    await tester.pumpAndSettle();
    expect(
      stage.focusedOf(['Shuffle', 'Play', 'Download', 'Convert']),
      'Download',
    );

    items.value = [stage.action('Play'), stage.action('Convert')];
    await tester.pumpAndSettle();
    await expectNoneFocused();
    await pressKey(tester, LogicalKeyboardKey.arrowUp);
    expect(stage.focusedOf(['Play', 'Convert']), 'Convert');
    items.value = [
      stage.action('Play'),
      stage.action('Convert', enabled: false),
    ];
    await tester.pumpAndSettle();
    await expectNoneFocused();
    await stage.press('Convert');
    expect(stage.isOpen, isTrue);
    expect(stage.called, isEmpty);

    await pressKey(tester, LogicalKeyboardKey.arrowDown);
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(stage.called, ['Play']);
  });
}

void _paperTests() {
  testWidgets('the paper has a faint print without colour, which is printed '
      'once for as long as the menu is open', (tester) async {
    final stage = MenuStage(tester);
    await stage.show(tokens: plainInks);
    final images = ImageLedger();
    await stage.openMenu([stage.action('Play'), stage.action('Convert')]);
    List<ui.Image> prints() => [
      for (final image in images.live)
        if (image.width == stage.paper.width.round()) image,
    ];

    final print = prints().single;
    for (final key in const [
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowUp,
    ]) {
      await pressKey(tester, key);
    }
    expect(prints().single, same(print));

    // Beside the words of a row, where only the paper is.
    final row = stage.placeOf('Convert').dy;
    final bare = Rect.fromLTRB(
      stage.paper.right - 180,
      row - 10,
      stage.paper.right - 30,
      row + 10,
    );
    final colours = (await stage.picture()).coloursIn(bare);
    final paper = plainInks.color(.panelAlt);
    // The colour of the text is green in these inks, the others are not.
    expect(colours.any((it) => it.g > paper.g), isTrue);
    expect(colours.any((it) => it.r > paper.r || it.b > paper.b), isFalse);

    await goBack(tester);
    expect(images.live.contains(print), isFalse);
  });
}
