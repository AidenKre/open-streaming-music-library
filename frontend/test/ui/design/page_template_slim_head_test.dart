import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_slim_head_bar.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/select_button.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/painted_parts.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'page_stage.dart';

final _listLine = find
    .textContaining(RegExp(r'tracks\s+·\s+11', caseSensitive: false))
    .hitTestable();

/// An album with a slim head, and tools that stay or not.
PageSpec _album({
  bool toolsStay = false,
  bool hasSlimHead = true,
  String slimTitle = 'Salt and Signal',
  VoidCallback? onSelect,
}) => PageSpec(
  title: const PageTitle('Night Drive'),
  exit: .back,
  headerButtons: [part('header button')],
  actions: [part('action')],
  tools: PageTools(
    tabs: part('tabs'),
    search: part('search'),
    sort: part('sort'),
    stays: toolsStay,
  ),
  select: SelectButton(isSelecting: false, onTap: onSelect ?? () {}),
  slimHead: hasSlimHead
      ? PageSlimHead(
          title: slimTitle,
          secondLine: 'Mira Velde',
          cover: part('cover', width: 100, height: 100),
          buttons: [part('slim button')],
          listLine: 'Tracks · 11',
        )
      : null,
  body: [pageRows(400)],
);

Widget _withBell(Widget page) =>
    PageFrameScope(bell: part('bell'), child: page);

void main() {
  setUpAll(loadAppFonts);

  _whenTests();
  _contentTests();
  _stayingToolsTests();
  _groundTests();
  _buildTests();
  _refreshTests();
  _headerEndTests();
  _firstLineStaysTests();
  _reachTests();
  _paddingTests();
  _focusTests();
}

void _whenTests() {
  testWidgets('the slim head is there while the whole header is scrolled away, '
      'and not before', (tester) async {
    final stage = PageStage(tester);
    await stage.show(_album(), frame: _withBell);
    final headerHeight = tester.getTopLeft(rowAt(0)).dy;
    expect(isSeen('cover'), isFalse);

    for (final (offset, isThere) in [
      (headerHeight - 4, false),
      (headerHeight + 1, true),
      (headerHeight + 5000, true),
      (headerHeight + 1, true),
      (headerHeight - 4, false),
      (0.0, false),
    ]) {
      await stage.scrollTo(offset);
      expect(isSeen('cover'), isThere, reason: 'at $offset');
    }
  });

  testWidgets('nothing stays at the top of a wide page, or of one without a '
      'slim head', (tester) async {
    for (final (size, hasSlimHead) in [
      (wideWindow, true),
      (compactWindow, false),
    ]) {
      final stage = PageStage(tester, size: size);
      await tester.pumpWidget(const SizedBox());
      await stage.show(_album(hasSlimHead: hasSlimHead), frame: _withBell);
      await stage.scrollTo(2000);

      final reason = 'at ${size.width}';
      expect(stage.firstRowSeen.top, 0, reason: reason);
      expect(isSeen('bell'), isFalse, reason: reason);
      expect(exitButton(), findsNothing, reason: reason);
    }
  });
}

void _contentTests() {
  testWidgets('the slim head has Back, the title with its second line and '
      'cover, the buttons, and the line of the list with Select, but no bell', (
    tester,
  ) async {
    var selects = 0;
    final stage = PageStage(tester);
    await stage.show(_album(onSelect: () => selects++), frame: _withBell);
    await stage.scrollTo(2000);

    final title = tester.getRect(find.text('Salt and Signal').hitTestable());
    final secondLine = tester.getRect(find.text('Mira Velde').hitTestable());
    final cover = targetOf(tester, 'cover');
    final button = targetOf(tester, 'slim button');
    final listLine = tester.getRect(_listLine);
    final select = tester.getRect(find.byType(SelectButton).hitTestable());

    expect(title.left, greaterThan(tester.getRect(exitButton()).right));
    expect(secondLine.top, greaterThanOrEqualTo(title.bottom - 1));
    expect(cover.size, const Size(40, 40));
    expect(cover.left, greaterThan(title.right));
    expect(button.left, greaterThan(cover.right));
    expect(button.right, closeTo(374, 0.1));
    expect(listLine.top, greaterThan(secondLine.bottom));
    expect(select.center.dy, closeTo(listLine.center.dy, 3));
    expect(select.left, greaterThan(listLine.right));
    for (final name in ['bell', 'header button', 'action', 'sort']) {
      expect(isSeen(name), isFalse, reason: name);
    }

    await tester.tap(find.byType(SelectButton).hitTestable());
    expect(selects, 1);
  });

  testWidgets('a title too long for the slim head is cut and moves no part', (
    tester,
  ) async {
    final places = <List<Rect>>[];
    for (final title in ['Tides', 'The Philharmonic Orchestra of the North']) {
      final stage = PageStage(tester);
      await tester.pumpWidget(const SizedBox());
      await stage.show(_album(slimTitle: title), frame: _withBell);
      await stage.scrollTo(2000);

      expect(tester.takeException(), isNull, reason: title);
      places.add([
        tester.getRect(exitButton()),
        targetOf(tester, 'cover'),
        targetOf(tester, 'slim button'),
        tester.getRect(_listLine),
      ]);
    }
    expect(places.last, places.first);
  });
}

void _stayingToolsTests() {
  testWidgets('tools stay at the top when the page says so, below the slim '
      'head where there is one', (tester) async {
    for (final (size, hasSlimHead) in [
      (compactWindow, true),
      (compactWindow, false),
      (wideWindow, true),
    ]) {
      final stage = PageStage(tester, size: size);
      await tester.pumpWidget(const SizedBox());
      await stage.show(
        _album(toolsStay: true, hasSlimHead: hasSlimHead),
        frame: _withBell,
      );
      await stage.scrollTo(2000);

      final reason = 'at ${size.width}, with a slim head $hasSlimHead';
      final tools = [
        for (final name in ['tabs', 'search', 'sort']) targetOf(tester, name),
      ];
      for (final name in ['tabs', 'search', 'sort']) {
        expect(isSeen(name), isTrue, reason: '$name $reason');
      }
      for (final tool in tools) {
        expect(
          stage.firstRowSeen.top,
          greaterThanOrEqualTo(tool.bottom),
          reason: reason,
        );
      }
      final hasSlim = hasSlimHead && size == compactWindow;
      expect(isSeen('cover'), hasSlim, reason: reason);
      if (hasSlim) {
        expect(tools.first.top, greaterThan(tester.getRect(_listLine).bottom));
      }
    }

    // Without Back the tabs and the search are on the line of the title.
    final stage = PageStage(tester, size: wideWindow);
    await tester.pumpWidget(const SizedBox());
    await stage.show(
      PageSpec(
        title: const PageTitle('Library'),
        tools: PageTools(
          tabs: part('tabs'),
          search: part('search'),
          sort: part('sort'),
          stays: true,
        ),
        body: [pageRows(400)],
      ),
    );
    await stage.scrollTo(2000);
    for (final name in ['tabs', 'search', 'sort']) {
      expect(isSeen(name), isTrue, reason: '$name beside the title');
      expect(
        stage.firstRowSeen.top,
        greaterThanOrEqualTo(targetOf(tester, name).bottom),
        reason: '$name beside the title',
      );
    }
  });
}

void _groundTests() {
  testWidgets('what lies behind the page shows through what stays, and the '
      'rows do not', (tester) async {
    const ground = Color(0xFF0000FF);
    const picture = ValueKey('picture');
    final stage = PageStage(tester);
    await stage.show(
      _album(toolsStay: true),
      frame: (page) => RepaintBoundary(
        key: picture,
        child: ColoredBox(color: ground, child: page),
      ),
    );
    // Halfway through a row.
    await stage.scrollTo(2025);

    final pixels = await PaintedPixels.of(tester, find.byKey(picture));
    final top = stage.firstRowSeen.top;
    // Without the edge itself, which may fall between two pixels.
    final staying = Rect.fromLTRB(0, 0, 370, top - 1);
    expect(top, greaterThan(200));
    expect(pixels.coloursIn(staying), contains(ground));
    expect(pixels.coloursIn(staying), isNot(contains(rowColor)));
    expect(pixels.coloursIn(Rect.fromLTRB(0, top + 1, 370, 800)), {rowColor});
  });
}

/// Whether [element] is a part of the header or the slim head. The rows have
/// none of these.
bool _isInHead(Element element) => switch (element.widget) {
  Button() || Display() || SelectButton() || RefreshButton() || Text() => true,
  _ => false,
};

void _buildTests() {
  testWidgets('scrolling builds neither head again while the slim head stays '
      'shown or stays hidden', (tester) async {
    final stage = PageStage(tester);
    final atFirst = await widgetsBuiltDuring(
      () => stage.show(_album(), frame: _withBell),
      where: _isInHead,
    );
    expect(atFirst.whereType<Display>(), isNotEmpty);
    final headerHeight = tester.getTopLeft(rowAt(0)).dy;

    for (final (where, offsets) in [
      ('hidden', [10.0, 40.0, headerHeight - 4, 20.0]),
      (
        'shown',
        [headerHeight + 30, headerHeight + 90, 9000.0, headerHeight + 2],
      ),
      ('hidden again', [headerHeight - 4, 30.0, 0.0]),
    ]) {
      // The first of them may bring the slim head or take it away.
      await stage.scrollTo(offsets.first);
      final builds = await widgetsBuiltDuring(() async {
        for (final offset in offsets.skip(1)) {
          await stage.scrollTo(offset);
        }
      }, where: _isInHead);
      expect(builds, isEmpty, reason: where);
    }
  });
}

final _refreshButtons = find.byType(RefreshButton);
final _selectButtons = find.byType(SelectButton);

void _refreshTests() {
  testWidgets('a refresh goes on while its button is scrolled away', (
    tester,
  ) async {
    final runs = <Completer<void>>[];
    final stage = PageStage(tester);
    await stage.show(
      PageSpec(
        title: const PageTitle('Library'),
        refresh: RefreshButton(
          onRefresh: () {
            runs.add(Completer());
            return runs.last.future;
          },
        ),
        slimHead: const PageSlimHead(title: 'Library'),
        body: [pageRows(400)],
      ),
    );
    Future<void> press() async {
      await tester.tap(find.byType(RefreshButton));
      await tester.pump();
    }

    await press();
    await stage.scrollTo(9000);
    await stage.scrollTo(0);
    await press();
    expect(runs, hasLength(1));

    runs.single.complete();
    // Heard first, then drawn: a pump without a time does not do both.
    await tester.pump(Duration.zero);
    await press();
    expect(runs, hasLength(2));
  });

  testWidgets('a refresh button beside Select is in the slim head too, and a '
      'press on any on the page makes all busy', (tester) async {
    final runs = <Completer<void>>[];
    RefreshButton refresh() => RefreshButton(
      onRefresh: () {
        runs.add(Completer());
        return runs.last.future;
      },
    );
    final stage = PageStage(tester);
    await stage.show(
      PageSpec(
        exit: .back,
        actions: [refresh()],
        refresh: refresh(),
        refreshPlace: .besideSelect,
        select: SelectButton(isSelecting: false, onTap: () {}),
        slimHead: const PageSlimHead(title: 'Tides', listLine: 'Tracks · 11'),
        body: [pageRows(400)],
      ),
    );
    expect(_refreshButtons, findsNWidgets(3));
    void expectSigns(String sign, String reason) {
      for (var index = 0; index < 3; index++) {
        expect(
          typedIn(tester, _refreshButtons.at(index)),
          sign,
          reason: reason,
        );
      }
    }

    for (final (index, (where, offset)) in [
      ('the header', 0.0),
      ('the slim head', 2000.0),
    ].indexed) {
      await stage.scrollTo(offset);
      expectSigns('<~>', 'before a press in $where');
      final button = _refreshButtons.hitTestable().last;
      final place = tester.getRect(button);
      final select = tester.getRect(_selectButtons.hitTestable());
      expect(select.left - place.right, closeTo(8, 0.1), reason: where);
      expect(place.center.dy, closeTo(select.center.dy, 0.1), reason: where);

      await tester.tap(button);
      await tester.pump();
      expectSigns('~', 'after a press in $where');
      expect(runs, hasLength(index + 1), reason: where);

      runs.last.complete();
      await tester.pump(Duration.zero);
    }
  });
}

/// An album whose cover and list line are drawn by the page itself.
PageSpec _albumWithOwnEnd({PageStart? start}) {
  final select = SelectButton(isSelecting: false, onTap: () {});
  return PageSpec(
    exit: .back,
    headerEnd: Column(
      crossAxisAlignment: .stretch,
      children: [
        part('large cover', height: 390),
        part('buttons', height: 100),
        Align(alignment: Alignment.centerRight, child: select),
      ],
    ),
    slimHead: PageSlimHead(
      title: 'Tides',
      cover: part('cover'),
      listLine: 'Tracks · 11',
      select: select,
    ),
    start: start,
    body: [pageRows(400)],
  );
}

void _headerEndTests() {
  testWidgets('a page that draws the end of its header has Select only there '
      'and in the slim head, which is not shown while the cover is in sight', (
    tester,
  ) async {
    final stage = PageStage(tester);
    await stage.show(_albumWithOwnEnd(), frame: _withBell);
    final largeCover = targetOf(tester, 'large cover');
    final firstRow = tester.getTopLeft(rowAt(0)).dy;
    expect(largeCover.top, closeTo(tester.getRect(exitButton()).bottom, 8));
    expect(
      tester.getRect(_selectButtons.hitTestable()).top,
      greaterThanOrEqualTo(targetOf(tester, 'buttons').bottom),
    );

    for (final offset in [0.0, 200.0, largeCover.bottom - 1]) {
      await stage.scrollTo(offset);
      expect(isSeen('cover'), isFalse, reason: 'at $offset');
      expect(_selectButtons.hitTestable(), findsOneWidget);
    }

    // The slim head ends right where the first row then begins.
    await stage.scrollTo(2000);
    final slimHeight = tester.getRect(find.byType(PageSlimHeadBar)).bottom;
    for (final (offset, isThere) in [
      (firstRow - slimHeight - 1, false),
      (firstRow - slimHeight + 1, true),
      (firstRow + 5000, true),
      (firstRow - slimHeight - 1, false),
    ]) {
      await stage.scrollTo(offset);
      expect(isSeen('cover'), isThere, reason: 'at $offset');
      expect(_selectButtons.hitTestable(), findsOneWidget);
      if (offset < firstRow) {
        expect(tester.getTopLeft(rowAt(0)).dy, closeTo(firstRow - offset, 0.1));
      }
    }
  });

  testWidgets('a page that draws the end of its header opens at its first row '
      'with the slim head right above that', (tester) async {
    final stage = PageStage(tester);
    await stage.show(_albumWithOwnEnd());
    final firstRow = tester.getTopLeft(rowAt(0)).dy;
    await stage.scrollTo(2000);
    final slimHead = tester.getRect(find.byType(PageSlimHeadBar));

    await stage.showOtherTab();
    await stage.show(
      _albumWithOwnEnd(start: StartAtOffset(firstRow - slimHead.bottom)),
    );
    await tester.pump();

    expect(isSeen('cover'), isTrue);
    expect(stage.firstRowSeen.row, 0);
    expect(stage.firstRowSeen.top, closeTo(slimHead.bottom, 0.5));
  });

  testWidgets('the end of a header scrolls away under the tools that stay', (
    tester,
  ) async {
    final stage = PageStage(tester);
    await stage.show(
      PageSpec(
        tools: PageTools(tabs: part('tabs'), stays: true),
        headerEnd: const MetaData(
          metaData: 'end',
          behavior: HitTestBehavior.opaque,
          child: SizedBox(height: 200),
        ),
        body: [pageRows(400)],
      ),
    );
    final end = find.byWidgetPredicate(
      (widget) => widget is MetaData && widget.metaData == 'end',
    );
    expect(
      tester.getRect(end).top,
      greaterThanOrEqualTo(targetOf(tester, 'tabs').bottom),
    );
    await stage.scrollTo(100);

    expect(end.hitTestable(at: const Alignment(0, 0.8)), findsOneWidget);
    expect(end.hitTestable(at: const Alignment(0, -0.2)), findsNothing);
    expect(isSeen('tabs'), isTrue);
  });
}

/// A page whose first line stays, and which draws a cover and a name itself.
PageSpec _track({String title = 'Night Drive'}) => PageSpec(
  exit: .close,
  showsBell: false,
  firstLineStays: true,
  headerButtons: [part('more', width: 48)],
  headerEnd: Column(
    crossAxisAlignment: .stretch,
    children: [part('large cover', height: 200), part('name', height: 100)],
  ),
  slimHead: PageSlimHead(
    title: title,
    secondLine: 'Mira Velde',
    buttons: [part('slim more', width: 48)],
  ),
  body: [pageRows(400)],
);

void _firstLineStaysTests() {
  testWidgets('a first line that stays keeps its place while the page scrolls '
      'away under it, and the slim head takes that place once the end of the '
      'header has come up to its own lower edge', (tester) async {
    final stage = PageStage(tester);
    await stage.show(_track(), frame: _withBell);
    final close = tester.getRect(exitButton(.close));
    final more = targetOf(tester, 'more');
    expect(isSeen('bell'), isFalse);
    // The header ends right below the first line and the 300 pixels of its end.
    final firstRow = tester.getTopLeft(rowAt(0)).dy;
    expect(firstRow, closeTo(more.bottom + 2 + 300, 0.5));

    await stage.scrollTo(180);
    expect(tester.getRect(exitButton(.close)), close);
    expect(targetOf(tester, 'more'), more);
    final cover = find.byKey(const ValueKey('large cover'));
    expect(tester.getTopLeft(cover).dy, lessThan(0));
    expect(cover.hitTestable(at: const Alignment(0, 0.9)), findsOneWidget);
    // Behind the first line a press does not meet it.
    expect(cover.hitTestable(at: const Alignment(0, 0.6)), findsNothing);

    await stage.scrollTo(2000);
    final slimHeight = tester.getRect(find.byType(PageSlimHeadBar)).bottom;
    for (final (offset, isSlim) in [
      (firstRow - slimHeight - 1, false),
      (firstRow - slimHeight + 1, true),
      (firstRow + 5000, true),
      (firstRow - slimHeight - 1, false),
    ]) {
      await stage.scrollTo(offset);
      expect(isSeen('slim more'), isSlim, reason: 'at $offset');
      expect(isSeen('more'), !isSlim, reason: 'at $offset');
      expect(tester.getRect(exitButton(.close)), close, reason: 'at $offset');
    }
    await stage.scrollTo(2000);
    expect(stage.firstRowSeen.top, closeTo(slimHeight, 0.5));

    // On a wide page nothing stays.
    final wide = PageStage(tester, size: wideWindow);
    await tester.pumpWidget(const SizedBox());
    await wide.show(_track());
    await wide.scrollTo(2000);
    expect(wide.firstRowSeen.top, 0);
    expect(exitButton(.close), findsNothing);
  });

  testWidgets('the slim head in place of a first line has its title in the '
      'middle between the buttons, cut where it is too long', (tester) async {
    for (final title in ['Tides', 'The Philharmonic Orchestra of the North']) {
      final stage = PageStage(tester);
      await tester.pumpWidget(const SizedBox());
      await stage.show(_track(title: title));
      await stage.scrollTo(2000);
      final left = tester.getRect(exitButton(.close)).right;
      final right = targetOf(tester, 'slim more').left;
      for (final line in [title, 'Mira Velde']) {
        final place = tester.getRect(find.text(line).hitTestable());
        expect(place.center.dx, closeTo((left + right) / 2, 1), reason: line);
        expect(place.left, greaterThanOrEqualTo(left), reason: line);
        expect(place.right, lessThanOrEqualTo(right), reason: line);
      }
    }
  });

  testWidgets('only one of a first line that stays and the slim head is read '
      'and gets the focus, and the focus does not scroll the page', (
    tester,
  ) async {
    final stage = PageStage(tester);
    await stage.show(_track());
    for (final (offset, isSlim) in [
      (0.0, false),
      (100.0, false),
      (2000.0, true),
    ]) {
      await stage.scrollTo(offset);
      expect(
        spokenLabels(tester).where((label) => label == 'Close'),
        hasLength(1),
        reason: 'at $offset',
      );
      final [close] = await _tabBackThrough(tester, presses: 1);
      expect(_isInSlimHead(close), isSlim, reason: 'at $offset');
      expect(stage.offset, offset);
    }
  });
}

/// The controls that get the focus with [presses] presses of Shift and Tab,
/// from the end of the page.
Future<List<BuildContext>> _tabBackThrough(
  WidgetTester tester, {
  required int presses,
}) async {
  primaryFocus?.unfocus();
  await tester.pump();
  final focused = <BuildContext>[];
  for (var press = 0; press < presses; press++) {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    focused.add(primaryFocus!.context!);
  }
  return focused;
}

/// Each Back and Select that a screen reader comes to.
List<String> _spokenControls(WidgetTester tester) => [
  for (final label in spokenLabels(tester))
    if (label == 'Back' || label == 'Select') label,
];

bool _isInSlimHead(BuildContext context) =>
    context.findAncestorWidgetOfExactType<PageSlimHeadBar>() != null;

void _reachTests() {
  for (final (name, spec) in [
    ('a page', _album),
    ('a page that draws the end of its header', _albumWithOwnEnd),
  ]) {
    testWidgets('the slim head of $name is read and gets the focus only while '
        'it is shown', (tester) async {
      final stage = PageStage(tester);
      await stage.show(spec());
      expect(_spokenControls(tester), ['Back', 'Select']);
      expect(
        (await _tabBackThrough(tester, presses: 5)).where(_isInSlimHead),
        isEmpty,
      );

      await stage.scrollTo(2000);
      expect(_spokenControls(tester), ['Back', 'Select']);
      final focused = await _tabBackThrough(tester, presses: 2);
      expect(focused.where(_isInSlimHead), hasLength(2));
    });
  }

  testWidgets('a button behind the slim head is not read, and the focus on it '
      'scrolls the page back until it is seen', (tester) async {
    final stage = PageStage(tester);
    await stage.show(_albumWithOwnEnd());
    final firstRow = tester.getTopLeft(rowAt(0)).dy;
    final slimHeight = tester.getSize(find.byType(PageSlimHeadBar)).height;
    final select = find.descendant(
      of: find.byType(Column),
      matching: _selectButtons,
    );
    for (final offset in [2000.0, firstRow - slimHeight + 1]) {
      await stage.scrollTo(offset);
      expect(isSeen('cover'), isTrue, reason: 'at $offset');
      expect(_spokenControls(tester), ['Back', 'Select']);
      final hidden = select.evaluate().singleWhere(
        (element) => !_isInSlimHead(element),
      );
      await Scrollable.ensureVisible(
        hidden,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
      await tester.pumpAndSettle();
      expect(isSeen('cover'), isFalse, reason: 'at $offset');
      final seen = _selectButtons.hitTestable().evaluate().single;
      expect(_isInSlimHead(seen), isFalse, reason: 'at $offset');
    }
  });
}

void _paddingTests() {
  testWidgets('the header, the slim head and the last row keep clear of the '
      'padding of the window', (tester) async {
    final stage = PageStage(tester);
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    await stage.show(_album(), frame: _withBell);
    expect(tester.getRect(exitButton()).top, greaterThanOrEqualTo(47));

    await stage.scrollTo(2000);
    expect(tester.getRect(exitButton()).top, greaterThanOrEqualTo(47));
    expect(isSeen('cover'), isTrue);

    await stage.scrollTo(stage.position.maxScrollExtent);
    expect(tester.getRect(rowAt(399)).bottom, lessThanOrEqualTo(810));
  });
}

void _focusTests() {
  testWidgets('a row that gets the focus is scrolled to right below the slim '
      'head', (tester) async {
    final nodes = [for (var row = 0; row < 60; row++) testFocusNode()];
    final stage = PageStage(tester);
    await stage.show(
      PageSpec(
        exit: .back,
        slimHead: const PageSlimHead(title: 'Tides', listLine: 'Tracks · 60'),
        body: [
          SliverFixedExtentList.builder(
            itemCount: nodes.length,
            itemExtent: rowHeight,
            itemBuilder: (_, row) =>
                Focus(focusNode: nodes[row], child: pageRow(row)),
          ),
        ],
      ),
    );
    await stage.scrollTo(1000);

    final row = stage.firstRowSeen.row - 2;
    await Scrollable.ensureVisible(
      nodes[row].context!,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
    await tester.pumpAndSettle();

    final seen = stage.firstRowSeen;
    expect(seen.top, greaterThan(50));
    expect(seen.row, row);
    expect(tester.getTopLeft(rowAt(row)).dy, closeTo(seen.top, 0.5));
  });
}
