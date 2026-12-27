import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/select_button.dart';
import 'package:frontend/ui/design/small_title.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/toner_patch.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'page_stage.dart';
import 'print_piece.dart';

final _title = find.byWidgetPredicate(
  (widget) => widget is Display || widget is SmallTitle,
);
final _refresh = find.byType(RefreshButton);
final _select = find.byType(SelectButton);
final _patch = find.byType(TonerPatch);

RefreshButton _refreshButton() => RefreshButton(onRefresh: () async {});

SelectButton _selectButton() => SelectButton(isSelecting: false, onTap: () {});

/// Shows [spec] in a new window of [size], where the frame has a [bell].
Future<PageStage> _open(
  WidgetTester tester,
  PageSpec spec, {
  Size size = compactWindow,
  Widget? bell,
}) async {
  final stage = PageStage(tester, size: size);
  await tester.pumpWidget(const SizedBox());
  await stage.show(
    spec,
    frame: (page) => PageFrameScope(bell: bell, child: page),
  );
  return stage;
}

/// Whether two parts stand side by side, on one line.
bool _areOnOneLine(Rect one, Rect other) =>
    one.top < other.bottom && other.top < one.bottom && !one.overlaps(other);

void main() {
  setUpAll(loadAppFonts);

  _absentPartTests();
  _titleTests();
  _crowdedLineTests();
  _refreshTests();
  _longWordTests();
  _patchTests();
  _lineTests();
  _narrowWideTests();
  _textScaleTests();
}

void _absentPartTests() {
  testWidgets('a page with nothing but its body begins with that', (
    tester,
  ) async {
    for (final size in [compactWindow, wideWindow]) {
      final spec = PageSpec(body: [pageRows(3)]);
      await _open(tester, spec, size: size);
      expect(tester.getTopLeft(rowAt(0)), Offset.zero, reason: '$size');
    }
  });

  testWidgets('a part that is not there leaves no gap on the first line', (
    tester,
  ) async {
    const some = [true, false];
    final titles = <Rect>{};
    final gaps = <double>{};
    for (final (hasRefresh, hasButton, hasBell) in [
      for (final refresh in some)
        for (final button in some)
          for (final bell in some) (refresh, button, bell),
    ]) {
      final spec = PageSpec(
        title: const PageTitle('Library'),
        refresh: hasRefresh ? _refreshButton() : null,
        headerButtons: [if (hasButton) part('button', width: 80)],
        body: [pageRows(3)],
      );
      await _open(tester, spec, bell: hasBell ? part('bell') : null);

      titles.add(tester.getRect(_title));
      final button = hasButton ? targetOf(tester, 'button') : null;
      final bell = hasBell ? targetOf(tester, 'bell') : null;
      final last = bell ?? button;
      if (last != null) expect(last.right, closeTo(374, 0.1));
      if (bell != null && button != null) gaps.add(bell.left - button.right);
    }
    expect(titles, hasLength(1));
    expect(gaps.single, inInclusiveRange(4, 16));
  });

  testWidgets('a page can leave the bell of the frame out, and has its room', (
    tester,
  ) async {
    for (final showsBell in [true, false]) {
      final spec = PageSpec(
        title: const PageTitle('Library'),
        showsBell: showsBell,
        headerButtons: [part('button')],
        body: [pageRows(3)],
      );
      await _open(tester, spec, bell: part('bell'));

      expect(isSeen('bell'), showsBell);
      final last = targetOf(tester, showsBell ? 'bell' : 'button');
      expect(last.right, closeTo(374, 0.1));
    }
  });

  testWidgets('what leads the first line stands at its left on compact, and is '
      'not on a wide page', (tester) async {
    final spec = PageSpec(leading: part('mark'), body: [pageRows(3)]);

    await _open(tester, spec, bell: part('bell'));
    expect(targetOf(tester, 'mark').left, closeTo(16, 2));
    expect(targetOf(tester, 'bell').right, closeTo(374, 0.1));
    expect(
      _areOnOneLine(targetOf(tester, 'mark'), targetOf(tester, 'bell')),
      isTrue,
    );

    await _open(tester, spec, size: wideWindow);
    expect(named('mark'), findsNothing);
    expect(tester.getTopLeft(rowAt(0)), Offset.zero);
  });
}

void _titleTests() {
  testWidgets('each kind of title has its size, and stands beside Back or on a '
      'line below it', (tester) async {
    for (final (size, title, step, isBesideExit) in [
      (compactWindow, const PageTitle('Tides'), OsmlType.displayCompact, false),
      (
        compactWindow,
        const PageTitle('Tides', isBesideExit: true),
        OsmlType.displayCompact,
        true,
      ),
      (wideWindow, const PageTitle('Tides'), OsmlType.display, true),
      (
        compactWindow,
        const PageTitle('Tides', kind: .item),
        OsmlType.displaySmall,
        false,
      ),
      (
        wideWindow,
        const PageTitle('Tides', kind: .item),
        OsmlType.displayLarge,
        false,
      ),
    ]) {
      final spec = PageSpec(title: title, exit: .back, body: [pageRows(3)]);
      await _open(tester, spec, size: size);

      final reason = '${title.kind} at ${size.width}';
      final exit = tester.getRect(exitButton());
      final place = tester.getRect(_title);
      expect(tester.widget<Display>(_title).step, step, reason: reason);
      expect(_areOnOneLine(exit, place), isBesideExit, reason: reason);
      if (isBesideExit) {
        expect(place.left, greaterThan(exit.right), reason: reason);
      } else {
        expect(place.top, greaterThanOrEqualTo(exit.bottom - 2));
      }
    }
  });

  testWidgets('the lines of a title stand right above and below it', (
    tester,
  ) async {
    for (final kind in PageTitleKind.values) {
      final spec = PageSpec(
        title: PageTitle(
          'Salt and Signal',
          kind: kind,
          lineAbove: 'Library · Album',
          lineBelow: 'Mira Velde',
        ),
        exit: .back,
        body: [pageRows(3)],
      );
      for (final size in [compactWindow, wideWindow]) {
        await _open(tester, spec, size: size);

        final reason = '${kind.name} at ${size.width}';
        final title = tester.getRect(_title);
        final above = tester.getRect(
          find.textContaining(
            RegExp(r'library\s+·\s+album', caseSensitive: false),
          ),
        );
        final below = tester.getRect(find.text('Mira Velde'));
        final exit = tester.getRect(exitButton());
        expect(above.bottom, lessThanOrEqualTo(title.top + 8), reason: reason);
        expect(
          above.top,
          kind.hasOwnLine
              ? greaterThan(exit.top)
              : greaterThanOrEqualTo(exit.top),
          reason: reason,
        );
        expect(
          below.top,
          greaterThanOrEqualTo(title.bottom - 8),
          reason: reason,
        );
        expect(
          below.bottom,
          lessThanOrEqualTo(tester.getRect(rowAt(0)).top),
          reason: reason,
        );
      }
    }
  });
}

void _crowdedLineTests() {
  testWidgets('a title that does not fit beside the buttons of the first line '
      'overlaps none of them', (tester) async {
    for (final (textScale, bellWidth) in [
      (1.0, 44.0),
      (1.0, 64.0),
      (1.3, 44.0),
      (1.3, 64.0),
    ]) {
      setTextScale(tester, textScale);
      final spec = PageSpec(
        title: const PageTitle('Library'),
        refresh: _refreshButton(),
        headerButtons: [
          part('wide button', width: 132),
          part('button', width: 52),
        ],
        body: [pageRows(3)],
      );
      await _open(tester, spec, bell: part('bell', width: bellWidth));

      final reason = 'text $textScale, bell $bellWidth';
      final buttons = [
        for (final name in ['wide button', 'button', 'bell'])
          targetOf(tester, name),
      ];
      _expectApartInWindow(tester, buttons, reason: reason);
      expect(_areOnOneLine(buttons.first, buttons.last), isTrue);
      final title = tester.getRect(_title);
      expect(title.top, greaterThanOrEqualTo(buttons.last.bottom));
      expect(title.left, closeTo(18, 0.1), reason: reason);
    }
  });

  testWidgets('a title beside Back goes below it only where the buttons leave '
      'too little room, and overlaps none of them', (tester) async {
    for (final textScale in [1.0, 1.3]) {
      setTextScale(tester, textScale);
      final lefts = <double>[];
      for (var width = 20.0; width <= 160; width += 5) {
        final spec = PageSpec(
          title: const PageTitle('Tides', isBesideExit: true),
          exit: .back,
          refresh: _refreshButton(),
          headerButtons: [part('button', width: width)],
          body: [pageRows(3)],
        );
        await _open(tester, spec);

        final reason = 'text $textScale, button $width';
        final exit = tester.getRect(exitButton());
        final button = targetOf(tester, 'button');
        _expectApartInWindow(tester, [exit, button], reason: reason);
        final title = tester.getRect(_title);
        lefts.add(title.left);
        expect(
          _areOnOneLine(exit, title),
          title.left > exit.right,
          reason: reason,
        );
      }
      expect(lefts.first, greaterThan(100));
      expect(lefts.last, closeTo(18, 0.1));
      expect(lefts, [...lefts]..sort((a, b) => b.compareTo(a)));
    }
  });
}

/// The title, the refresh button and [buttons] are between the sides of the
/// window, above the first row, and none lies over another.
void _expectApartInWindow(
  WidgetTester tester,
  List<Rect> buttons, {
  required String reason,
}) {
  expect(tester.takeException(), isNull, reason: reason);
  final firstRow = tester.getRect(rowAt(0));
  final parts = [tester.getRect(_title), tester.getRect(_refresh), ...buttons];
  for (final (index, one) in parts.indexed) {
    expect(one.left, greaterThanOrEqualTo(0), reason: reason);
    expect(one.right, lessThanOrEqualTo(compactWindow.width), reason: reason);
    expect(one.bottom, lessThanOrEqualTo(firstRow.top), reason: reason);
    for (final other in parts.skip(index + 1)) {
      expect(one.overlaps(other), isFalse, reason: '$reason, $one, $other');
    }
  }
}

/// Pages on which the title leaves room for the refresh button.
final _refreshedPages =
    <({String name, Size size, PageTitle title, PageExit? exit})>[
      (
        name: 'a page on compact',
        size: compactWindow,
        title: const PageTitle('Library', lineBelow: '23 albums'),
        exit: null,
      ),
      (
        name: 'an album on compact',
        size: compactWindow,
        title: const PageTitle('Tides', kind: .item, lineAbove: 'Album'),
        exit: .back,
      ),
      (
        name: 'a page on wide',
        size: wideWindow,
        title: const PageTitle('Downloaded', lineBelow: '70 tracks'),
        exit: .back,
      ),
      (
        name: 'an album on wide',
        size: wideWindow,
        title: const PageTitle('Tides', kind: .item, lineAbove: 'Album'),
        exit: .back,
      ),
      (
        name: 'a page on wide with its tabs beside the title',
        size: wideWindow,
        title: const PageTitle('Library', lineBelow: '23 albums'),
        exit: null,
      ),
    ];

/// Where each part of a page is but the patch, which takes the room that is
/// left.
Map<String, Rect> _placesOfAll(WidgetTester tester) => {
  'title': tester.getRect(_title),
  if (exitButton().evaluate().isNotEmpty) 'exit': tester.getRect(exitButton()),
  'select': tester.getRect(_select),
  for (final name in ['button', 'bell', 'action', 'tabs', 'search', 'sort'])
    if (named(name).evaluate().isNotEmpty) name: targetOf(tester, name),
  'first row': tester.getRect(rowAt(0)),
};

void _refreshTests() {
  for (final (:name, :size, :title, :exit) in _refreshedPages) {
    testWidgets('no other part has another place because of the refresh '
        'button: $name', (tester) async {
      // There the search has the right end of the line.
      final hasButtons = size == compactWindow || exit != null;
      PageSpec spec({RefreshButton? refresh, RefreshPlace? place}) => PageSpec(
        title: title,
        exit: exit,
        tonerPatch: const TonerPatch(),
        headerButtons: [if (hasButtons) part('button')],
        refresh: refresh,
        refreshPlace: place ?? .afterTitle,
        actions: [part('action')],
        tools: PageTools(
          tabs: part('tabs', width: 200),
          search: part('search'),
          sort: part('sort'),
        ),
        select: _selectButton(),
        body: [pageRows(3)],
      );
      final bell = hasButtons ? part('bell') : null;
      await _open(tester, spec(), size: size, bell: bell);
      final without = _placesOfAll(tester);

      for (final place in RefreshPlace.values) {
        await _open(
          tester,
          spec(refresh: _refreshButton(), place: place),
          size: size,
          bell: bell,
        );
        final places = _placesOfAll(tester);
        expect(places, without, reason: place.name);

        final refresh = tester.getRect(_refresh);
        final (:left, :right) = switch (place) {
          .afterTitle => (left: places['title']!, right: null),
          .besideSelect => (left: null, right: places['select']!),
        };
        if (left != null) {
          expect(refresh.left - left.right, inInclusiveRange(0, 16));
        }
        if (right != null) {
          expect(right.left - refresh.right, inInclusiveRange(0, 16));
        }
        expect(_areOnOneLine(refresh, left ?? right!), isTrue);
        for (final MapEntry(:key, :value) in places.entries) {
          expect(refresh.overlaps(value), isFalse, reason: '$place, $key');
        }
      }
    });
  }

  testWidgets('a title too long for both wraps, and the refresh button stays '
      'in the window', (tester) async {
    final spec = PageSpec(
      title: const PageTitle('Songs for a very long drive home', kind: .item),
      refresh: _refreshButton(),
      tonerPatch: const TonerPatch(),
      body: [pageRows(3)],
    );
    await _open(tester, spec);

    final title = tester.getRect(_title);
    final refresh = tester.getRect(_refresh);
    expect(title.height, greaterThan(50));
    expect(refresh.left, greaterThanOrEqualTo(title.right));
    expect(refresh.right, lessThanOrEqualTo(376));
    expect(tester.getRect(rowAt(0)).top, greaterThanOrEqualTo(title.bottom));
  });
}

/// A word of 34 letters.
const _longWord = 'Supercalifragilisticexpialidocious';

void _longWordTests() {
  testWidgets('a word wider than the page breaks, and the refresh button after '
      'it stays in the window', (tester) async {
    for (final textScale in [1.0, 1.3]) {
      setTextScale(tester, textScale);
      for (final kind in PageTitleKind.values) {
        final spec = PageSpec(
          title: PageTitle(_longWord, kind: kind),
          exit: .back,
          refresh: _refreshButton(),
          body: [pageRows(3)],
        );
        await _open(tester, spec);

        final reason = '$kind at $textScale';
        final title = tester.getRect(_title);
        final refresh = tester.getRect(_refresh);
        final lines = linesOf(tester, _title);
        expect(lines.length, greaterThan(1), reason: reason);
        expect(
          lines.map((line) => line.text).join().toUpperCase(),
          'SUPERCALIFRAGILISTICEXPIALIDOCIOUS',
          reason: reason,
        );
        for (final line in lines) {
          expect(line.rect.right, lessThan(refresh.left), reason: reason);
        }
        expect(refresh.left, greaterThanOrEqualTo(title.right), reason: reason);
        expect(refresh.right, lessThanOrEqualTo(374.1), reason: reason);
        expect(_refresh.hitTestable(), findsOneWidget, reason: reason);
        final firstRow = tester.getRect(rowAt(0));
        expect(
          firstRow.top,
          greaterThanOrEqualTo(title.bottom),
          reason: reason,
        );
      }
    }
  });

  testWidgets('a word wider than the room before the search breaks there', (
    tester,
  ) async {
    final spec = PageSpec(
      title: const PageTitle('$_longWord$_longWord'),
      refresh: _refreshButton(),
      tools: PageTools(search: part('search', width: 228)),
      body: [pageRows(3)],
    );
    await _open(tester, spec, size: const Size(1000, 800));

    final refresh = tester.getRect(_refresh);
    expect(refresh.left, greaterThanOrEqualTo(tester.getRect(_title).right));
    expect(refresh.right, lessThanOrEqualTo(targetOf(tester, 'search').left));
  });
}

void _patchTests() {
  testWidgets('the toner patch says nothing to a screen reader and is behind '
      'no button', (tester) async {
    PageSpec spec({required TonerPatch? patch, PageTitle? title}) => PageSpec(
      title: title,
      exit: .back,
      tonerPatch: patch,
      refresh: title == null ? null : _refreshButton(),
      headerButtons: [part('button', width: 40)],
      body: [pageRows(3)],
    );
    const beside = PageTitle('Up', isBesideExit: true);
    for (final title in [null, beside, const PageTitle('Tides', kind: .item)]) {
      final bell = part('bell', width: 40);
      await _open(tester, spec(patch: null, title: title), bell: bell);
      final spoken = spokenLabels(tester);
      await _open(
        tester,
        spec(patch: const TonerPatch(), title: title),
        bell: bell,
      );

      final reason = '${title?.kind}, ${title?.isBesideExit}';
      final patch = tester.getRect(_patch);
      expect(spokenLabels(tester), spoken, reason: reason);
      expect(spoken, contains('Back'), reason: reason);
      expect(patch.width, greaterThan(20), reason: reason);
      final others = [
        tester.getRect(exitButton()),
        targetOf(tester, 'button'),
        targetOf(tester, 'bell'),
        if (title != null) ...[
          tester.getRect(_title),
          tester.getRect(_refresh),
        ],
      ];
      for (final other in others) {
        expect(patch.overlaps(other), isFalse, reason: '$reason, $other');
      }
      if (title != null) {
        final refresh = tester.getRect(_refresh);
        expect(patch.left, greaterThanOrEqualTo(refresh.right), reason: reason);
        expect(_areOnOneLine(patch, refresh), isTrue, reason: reason);
      }
    }
  });
}

/// The page of the library, whose parts stand on fewer lines where it is wide.
final _library = PageSpec(
  title: const PageTitle('Library', lineBelow: '23 albums'),
  actions: [part('action')],
  tools: PageTools(
    tabs: part('tabs', width: 300),
    search: part('search', width: 200),
    sort: part('sort', width: 160),
  ),
  select: _selectButton(),
  body: [pageRows(3)],
);

void _lineTests() {
  testWidgets('on compact each of the tools has its line below the actions, '
      'and the last line has the line of the title and Select', (tester) async {
    await _open(tester, _library);

    final lines = [
      tester.getRect(_title),
      for (final name in ['action', 'tabs', 'search', 'sort'])
        targetOf(tester, name),
      tester.getRect(_select),
      tester.getRect(rowAt(0)),
    ];
    for (var line = 1; line < lines.length; line++) {
      expect(
        lines[line].top,
        greaterThanOrEqualTo(lines[line - 1].bottom - 2),
        reason: 'line $line',
      );
    }
    final lineBelow = tester.getRect(find.text('23 albums'));
    final select = tester.getRect(_select);
    expect(lineBelow.center.dy, closeTo(select.center.dy, 3));
    expect(lineBelow.right, lessThan(select.left));
    expect(select.right, closeTo(374, 2.1));

    for (final (reachesEdges, left) in [(false, 16), (true, 0)]) {
      final tools = PageTools(
        sort: part('sort'),
        sortReachesEdges: reachesEdges,
      );
      await _open(tester, PageSpec(tools: tools, body: [pageRows(3)]));
      expect(targetOf(tester, 'sort').left, left);
    }
  });

  testWidgets('on a wide page the tabs and the search are on the line of the '
      'title, and the sort is on that of the actions', (tester) async {
    await _open(tester, _library, size: wideWindow);

    final title = tester.getRect(_title);
    final tabs = targetOf(tester, 'tabs');
    final search = targetOf(tester, 'search');
    final action = targetOf(tester, 'action');
    final sort = targetOf(tester, 'sort');
    final select = tester.getRect(_select);
    final lineBelow = tester.getRect(find.text('23 albums'));

    expect(_areOnOneLine(title, tabs), isTrue);
    expect(tabs.left, greaterThan(title.right));
    expect(_areOnOneLine(tabs, search), isTrue);
    expect(search.right, closeTo(1240, 0.1));
    expect(lineBelow.top, greaterThanOrEqualTo(tabs.bottom - 12));
    expect(lineBelow.left, greaterThan(title.right));
    expect(_areOnOneLine(action, sort), isTrue);
    expect(_areOnOneLine(sort, select), isTrue);
    expect(sort.top, greaterThanOrEqualTo(title.bottom - 12));
    expect(select.right, closeTo(1240, 2.1));

    // Without a title the words of the tabs begin at the margin, not their
    // edge.
    final tools = PageTools(tabs: part('tabs', width: 300));
    await _open(
      tester,
      PageSpec(tools: tools, body: [pageRows(3)]),
      size: wideWindow,
    );
    expect(targetOf(tester, 'tabs').left, 28);
  });

  testWidgets('actions that do not fit go on in the next row', (tester) async {
    final spec = PageSpec(
      actions: [for (final name in 'abcd'.split('')) part(name, width: 150)],
      body: [pageRows(3)],
    );
    await _open(tester, spec);

    final [a, b, c, d] = [
      for (final name in 'abcd'.split('')) targetOf(tester, name),
    ];
    expect(_areOnOneLine(a, b), isTrue);
    expect(c.top, greaterThanOrEqualTo(a.bottom));
    expect(c.left, a.left);
    expect(_areOnOneLine(c, d), isTrue);
    expect(tester.getRect(rowAt(0)).top, greaterThanOrEqualTo(d.bottom));
  });
}

/// The page of the library with parts as wide as the approved ones, [width]
/// pixels wide in a wide window.
Future<void> _openNarrowLibrary(
  WidgetTester tester, {
  required double width,
  required double textScale,
}) async {
  final spec = PageSpec(
    title: const PageTitle(
      'Library',
      lineBelow: '6 artists  ·  23 albums  ·  7 singles  ·  219 tracks',
    ),
    refresh: _refreshButton(),
    tools: PageTools(
      tabs: part('tabs', width: 351 * textScale),
      search: part('search', width: 228, height: 38 * textScale),
    ),
    body: [pageRows(3)],
  );
  final stage = PageStage(tester, size: wideWindow);
  setTextScale(tester, textScale);
  await tester.pumpWidget(const SizedBox());
  await stage.show(
    spec,
    frame: (page) => OsmlLayoutBuilder(
      builder: (_, _) => Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: width, child: page),
      ),
    ),
  );
}

void _narrowWideTests() {
  testWidgets('beside a docked queue the title of a wide page stays on one '
      'line, and the tabs go below it only where they do not fit', (
    tester,
  ) async {
    for (final (width, textScale, tabsAreBeside) in [
      (1280.0, 1.0, true),
      (880.0, 1.0, true),
      (840.0, 1.0, false),
      (760.0, 1.0, false),
      (1280.0, 1.3, true),
      // The search is too high here for the line of the tabs to go below it.
      (1000.0, 1.3, false),
      (880.0, 1.3, false),
      (840.0, 1.3, false),
      (760.0, 1.3, false),
    ]) {
      await _openNarrowLibrary(tester, width: width, textScale: textScale);

      final reason = 'at $width, text $textScale';
      final title = tester.getRect(_title);
      final parts = {
        'title': title,
        'refresh': tester.getRect(_refresh),
        'tabs': targetOf(tester, 'tabs'),
        'search': targetOf(tester, 'search'),
        'line': tester.getRect(find.textContaining('219 tracks')),
        'first row': tester.getRect(rowAt(0)),
      };
      expect(title.height, lessThan(55 * textScale), reason: reason);
      expect(
        _areOnOneLine(title, parts['tabs']!),
        tabsAreBeside,
        reason: reason,
      );
      expect(_areOnOneLine(title, parts['search']!), isTrue, reason: reason);
      expect(parts['search']!.right, closeTo(width - 40, 0.1), reason: reason);
      expect(parts['line']!.height, lessThan(20 * textScale), reason: reason);
      final rects = parts.entries.toList();
      for (final (index, one) in rects.indexed) {
        expect(one.value.left, greaterThanOrEqualTo(0), reason: reason);
        expect(one.value.right, lessThanOrEqualTo(width), reason: reason);
        for (final other in rects.skip(index + 1)) {
          expect(
            one.value.deflate(2).overlaps(other.value.deflate(2)),
            isFalse,
            reason: '${one.key} and ${other.key} $reason',
          );
        }
      }
    }
  });
}

void _textScaleTests() {
  testWidgets('all text on the page grows to 130% and no further', (
    tester,
  ) async {
    setTextScale(tester, 2);
    final sizes = <String, double>{};
    Widget reader(String place) => Builder(
      builder: (context) {
        sizes[place] = MediaQuery.textScalerOf(context).scale(10);
        return const SizedBox(width: 20, height: 20);
      },
    );
    final spec = PageSpec(
      actions: [reader('header')],
      bottomSlot: reader('bottom slot'),
      body: [SliverToBoxAdapter(child: reader('body'))],
    );
    await PageStage(tester).show(spec);

    expect(sizes.keys, unorderedEquals(['header', 'bottom slot', 'body']));
    for (final MapEntry(key: place, value: size) in sizes.entries) {
      expect(size, closeTo(13, 1e-9), reason: place);
    }
  });
}
