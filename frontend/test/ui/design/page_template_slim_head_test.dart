import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/select_button.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/pressables.dart';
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
  title: const PageTitle('Night Drive', kind: .item, lineAbove: 'Album'),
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
  _keptStateTests();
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

/// Records the parts of the header and the slim head that are built while
/// [body] runs. The rows have none of these.
Future<List<Widget>> _headBuildsDuring(Future<void> Function() body) async {
  final builds = <Widget>[];
  debugOnRebuildDirtyWidget = (element, _) {
    final widget = element.widget;
    switch (widget) {
      case Button() || Display() || SelectButton() || RefreshButton() || Text():
        builds.add(widget);
    }
  };
  try {
    await body();
  } finally {
    debugOnRebuildDirtyWidget = null;
  }
  return builds;
}

void _buildTests() {
  testWidgets('scrolling builds neither head again while the slim head stays '
      'shown or stays hidden', (tester) async {
    final stage = PageStage(tester);
    final atFirst = await _headBuildsDuring(
      () => stage.show(_album(), frame: _withBell),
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
      final builds = await _headBuildsDuring(() async {
        for (final offset in offsets.skip(1)) {
          await stage.scrollTo(offset);
        }
      });
      expect(builds, isEmpty, reason: where);
    }
  });
}

void _keptStateTests() {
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
