import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/scrollbar.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import 'page_stage.dart';

const _title = PageTitle('Tracks');

/// A page of 200 rows below its title.
PageSpec _list({PageStart? start, Widget? bottomSlot, int rows = 200}) =>
    PageSpec(
      title: _title,
      start: start,
      bottomSlot: bottomSlot,
      body: [pageRows(rows)],
    );

void main() {
  setUpAll(loadAppFonts);

  _buildTests();
  _scopeTests();
  _bottomSlotTests();
  _startTests();
  _listValueTests();
  _backStepTests();
  _wholeListTests();
  _innerListTests();
  _coastingTests();
}

void _buildTests() {
  testWidgets('of 48,000 rows those in sight and one screen ahead are built, '
      'at the top and after a jump to the middle', (tester) async {
    final built = <int>{};
    final stage = PageStage(tester);
    await stage.show(
      PageSpec(
        title: _title,
        body: [pageRows(48000, onBuild: built.add)],
      ),
    );

    // Two windows of 844, less the head of the page.
    final headHeight = tester.getTopLeft(rowAt(0)).dy;
    expect(built.reduce(min), 0);
    expect(built.reduce(max), closeTo((1688 - headHeight) / 50, 1));
    expect(built, hasLength(built.reduce(max) + 1));

    built.clear();
    stage.position.jumpTo(headHeight + 24000 * 50);
    await tester.pump();
    // 844 pixels are 16.9 rows: that many before row 24000, twice that after.
    expect(built.reduce(min), closeTo(23983, 1));
    expect(built.reduce(max), closeTo(24033, 1));
    expect(built, hasLength(built.reduce(max) - built.reduce(min) + 1));
  });
}

void _scopeTests() {
  testWidgets('a page opens at the offset of the frame, in its first frame, '
      'and tells it each scroll', (tester) async {
    final told = <double>[];
    final stage = PageStage(tester);
    await stage.show(
      _list(),
      frame: (page) => PageFrameScope(
        startOffset: 1200,
        onOffset: told.add,
        toTopCount: 3,
        child: page,
      ),
    );
    expect(stage.offset, 1200);

    await tester.drag(find.byType(PageTemplate), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(stage.offset, greaterThan(1300));
    expect(told.last, stage.offset);

    await stage.scrollTo(90);
    expect(told.last, 90);
  });

  testWidgets('a page goes to its top each time the count of the frame rises, '
      'and stays when it falls or the offset to start at changes', (
    tester,
  ) async {
    final stage = PageStage(tester);
    Future<double> offsetWith({
      required int count,
      required double start,
    }) async {
      await stage.show(
        _list(),
        frame: (page) =>
            PageFrameScope(startOffset: start, toTopCount: count, child: page),
      );
      await tester.pumpAndSettle();
      return stage.offset;
    }

    expect(await offsetWith(count: 3, start: 1200), 1200);
    expect(await offsetWith(count: 3, start: 500), 1200);
    expect(await offsetWith(count: 2, start: 500), 1200);
    expect(await offsetWith(count: 3, start: 500), 0);

    await stage.scrollTo(800);
    expect(await offsetWith(count: 3, start: 500), 800);
    expect(await offsetWith(count: 4, start: 500), 0);
  });

  testWidgets('without a frame a page opens at its top', (tester) async {
    final stage = PageStage(tester);
    await stage.show(_list());
    expect(stage.offset, 0);

    await stage.scrollTo(700);
    expect(stage.offset, 700);
  });

  testWidgets('the scrollbar shows at first only where the frame says so', (
    tester,
  ) async {
    bool isShownAtFirst() =>
        tester.widget<OsmlScrollbar>(find.byType(OsmlScrollbar)).shownAtFirst;

    await PageStage(tester).show(_list());
    expect(isShownAtFirst(), isFalse);

    await tester.pumpWidget(const SizedBox());
    await PageStage(tester).show(
      _list(),
      frame: (page) => PageFrameScope(showsScrollbar: true, child: page),
    );
    expect(isShownAtFirst(), isTrue);
  });
}

void _bottomSlotTests() {
  testWidgets('without a frame the bottom slot is on the page, along its lower '
      'edge and below the last row', (tester) async {
    final stage = PageStage(tester);
    await stage.show(_list(bottomSlot: part('select bar', height: 120)));

    expect(isSeen('select bar'), isTrue);
    expect(targetOf(tester, 'select bar').bottom, 844);
    await stage.scrollTo(stage.position.maxScrollExtent);
    expect(tester.getRect(rowAt(199)).bottom, lessThanOrEqualTo(724));

    await stage.show(_list());
    expect(named('select bar'), findsNothing);
  });

  testWidgets('a frame with a place for the bottom slot has it there, and the '
      'page has none', (tester) async {
    final place = BottomSlotPlace();
    final stage = PageStage(tester);
    Widget inFrame(Widget page) => Column(
      children: [
        Expanded(
          child: PageFrameScope(place: place, child: page),
        ),
        SizedBox(
          height: 60,
          child: BottomSlotView(place: place, empty: part('mini player')),
        ),
      ],
    );
    final slot = part('select bar');

    await stage.show(_list(), frame: inFrame);
    expect(isSeen('mini player'), isTrue);

    await stage.show(_list(bottomSlot: slot), frame: inFrame);
    expect(named('mini player'), findsNothing);
    expect(named('select bar'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(BottomSlotView),
        matching: named('select bar'),
      ),
      findsOneWidget,
    );

    await stage.show(_list(), frame: inFrame);
    expect(isSeen('mini player'), isTrue);
  });
}

void _startTests() {
  testWidgets('a start place wins over the offset of the frame, also when the '
      'page is opened again, and is read only then', (tester) async {
    final stage = PageStage(tester);
    var kept = 1200.0;
    Future<double> offsetAt(double start) async {
      await stage.show(
        _list(start: StartAtOffset(start)),
        frame: (page) => PageFrameScope(
          startOffset: kept,
          onOffset: (offset) => kept = offset,
          child: page,
        ),
      );
      return stage.offset;
    }

    expect(await offsetAt(700), 700);
    await stage.scrollTo(300);
    expect(await offsetAt(900), 300);

    await stage.showOtherTab();
    expect(kept, 300);
    expect(await offsetAt(900), 900);
  });

  testWidgets('a start place past the end of the page is its end', (
    tester,
  ) async {
    // Of 40 rows some are out of sight, of 3 none.
    for (final (rows, isScrolled) in [(40, true), (3, false)]) {
      for (final start in const [
        StartAtOffset(90000),
        StartAtRow(900, rowHeight: rowHeight),
      ]) {
        final stage = PageStage(tester);
        await tester.pumpWidget(const SizedBox());
        await stage.show(_list(start: start, rows: rows));
        await tester.pumpAndSettle();

        final reason = '$rows rows, $start';
        expect(stage.offset, stage.position.maxScrollExtent, reason: reason);
        expect(stage.offset > 0, isScrolled, reason: reason);
      }
    }
  });

  const slimHead = PageSlimHead(title: 'Queue', listLine: 'Next · 200');
  PageTools tools({required bool stays}) =>
      PageTools(tabs: part('tabs'), sort: part('sort'), stays: stays);
  for (final (stays, slim, toolsSeen) in [
    ('nothing', null, false),
    ('the slim head', slimHead, false),
    ('the tools', null, true),
    ('the slim head and the tools', slimHead, true),
  ]) {
    testWidgets('a page that starts at a row has it right below what stays: '
        '$stays', (tester) async {
      final stage = PageStage(tester);
      await stage.show(
        PageSpec(
          title: _title,
          exit: .back,
          tools: tools(stays: toolsSeen),
          slimHead: slim,
          start: const StartAtRow(40, rowHeight: rowHeight, before: 30),
          body: [
            const SliverToBoxAdapter(child: SizedBox(height: 30)),
            pageRows(200),
          ],
        ),
        frame: (page) => PageFrameScope(startOffset: 1200, child: page),
      );
      await tester.pumpAndSettle();

      final (:row, :top) = stage.firstRowSeen;
      expect(row, 40);
      expect(tester.getTopLeft(rowAt(40)).dy, closeTo(top, 1));
      expect(isSeen('sort'), toolsSeen);
      expect(exitButton().evaluate().isNotEmpty, slim != null);
      if (toolsSeen) {
        expect(top, greaterThanOrEqualTo(targetOf(tester, 'sort').bottom));
      } else if (slim == null) {
        expect(top, 0);
      }
    });
  }
}

void _listValueTests() {
  testWidgets('a new list value goes to the top, a changed row does not', (
    tester,
  ) async {
    final stage = PageStage(tester);
    Future<double> offsetWith({required String order, int rows = 200}) async {
      await stage.show(
        PageSpec(
          title: _title,
          listValue: ('albums', order),
          body: [pageRows(rows)],
        ),
      );
      await tester.pumpAndSettle();
      return stage.offset;
    }

    await offsetWith(order: 'title');
    await stage.scrollTo(1000);
    expect(await offsetWith(order: 'title', rows: 199), 1000);
    expect(await offsetWith(order: 'year', rows: 199), 0);
  });
}

/// A page whose way back is through the list values it had. [rowsOf] says how
/// many rows a value has.
class _Sections {
  _Sections(this._stage, String first, {this.rowsOf = _many})
    : _values = [first];

  final PageStage _stage;
  final int Function(String value) rowsOf;
  final List<String> _values;

  static int _many(String _) => 200;

  String get shown => _values.last;
  bool get hasEarlier => _values.length > 1;

  void open(String value) {
    _values.add(value);
    _stage.put(spec());
  }

  PageSpec spec() => PageSpec(
    title: _title,
    listValue: shown,
    onBack: () {
      if (!hasEarlier) return false;
      _values.removeLast();
      _stage.put(spec());
      return true;
    },
    body: [pageRows(rowsOf(shown))],
  );
}

void _wholeListTests() {
  testWidgets('a whole list that a search has left is back at the offset it '
      'had, and each search begins at the top', (tester) async {
    final stage = PageStage(tester);
    PageSpec spec(String searched) => PageSpec(
      title: _title,
      listValue: searched,
      returnsToPlace: searched.isEmpty,
      body: [pageRows(searched == 'moon' ? 3 : 200)],
    );
    Future<double> offsetWith(String searched) async {
      await stage.show(spec(searched));
      final first = stage.offset;
      await tester.pumpAndSettle();
      expect(stage.offset, first, reason: 'it moved after the first frame');
      return first;
    }

    await stage.show(spec(''));
    await stage.scrollTo(700);
    expect(await offsetWith('m'), 0);
    await stage.scrollTo(300);
    expect(await offsetWith('moon'), 0);
    expect(await offsetWith('m'), 0);
    expect(await offsetWith(''), 700);
    await stage.scrollTo(100);
    expect(await offsetWith('m'), 0);
    expect(await offsetWith(''), 100);
  });
}

void _backStepTests() {
  testWidgets('a list value that comes from the way back has the offset it '
      'had, also after a list too short to scroll', (tester) async {
    final stage = PageStage(tester);
    final sections = _Sections(
      stage,
      'overview',
      rowsOf: (value) => value == 'overview' ? 200 : 3,
    );
    await stage.show(sections.spec());
    await stage.scrollTo(700);

    sections.open('albums');
    await tester.pumpAndSettle();
    expect(stage.offset, 0);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(sections.shown, 'overview');
    expect(stage.offset, 700);
  });

  testWidgets('a step back that keeps the list value does not count for a '
      'later change', (tester) async {
    final stage = PageStage(tester);
    PageSpec spec(String value) => PageSpec(
      title: _title,
      listValue: value,
      onBack: () => true,
      body: [pageRows(200)],
    );
    await stage.show(spec('overview'));
    await stage.scrollTo(700);
    await stage.show(spec('albums'));
    await tester.pumpAndSettle();
    await stage.scrollTo(400);

    await tester.binding.handlePopRoute();
    for (var frame = 0; frame < 3; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(stage.offset, 400);

    await stage.show(spec('overview'));
    await tester.pumpAndSettle();
    expect(stage.offset, 0);
  });

  testWidgets('over many steps a new list value opens at the top, and one that '
      'comes back is where it was left', (tester) async {
    final random = Random(7);
    final stage = PageStage(tester);
    final sections = _Sections(stage, 'a');
    await stage.show(sections.spec());
    final left = <String, double>{};
    var expected = 0.0;

    for (var step = 0; step < 80; step++) {
      switch (random.nextInt(3)) {
        case 0:
          expected = random.nextInt(3000).toDouble();
          await stage.scrollTo(expected);
        case 1:
          left[sections.shown] = expected;
          final others = ['a', 'b', 'c', 'd']..remove(sections.shown);
          sections.open(others[random.nextInt(3)]);
          expected = 0;
        case _ when sections.hasEarlier:
          left[sections.shown] = expected;
          await tester.binding.handlePopRoute();
          expected = left[sections.shown]!;
      }
      await tester.pumpAndSettle();
      expect(stage.offset, expected, reason: 'step $step');
    }
  });
}

void _innerListTests() {
  testWidgets('a list inside the page that is scrolled sideways does not count '
      'as the scrolling of the page', (tester) async {
    final told = <double>[];
    final stage = PageStage(tester);
    await stage.show(
      PageSpec(
        title: _title,
        body: [
          SliverToBoxAdapter(
            child: SizedBox(
              height: 100,
              child: ListView.builder(
                key: const ValueKey('rail'),
                scrollDirection: Axis.horizontal,
                itemCount: 20,
                itemExtent: 100,
                itemBuilder: (_, item) => part('item $item'),
              ),
            ),
          ),
          pageRows(200),
        ],
      ),
      frame: (page) => PageFrameScope(onOffset: told.add, child: page),
    );

    await tester.drag(named('rail'), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(targetOf(tester, 'item 3').left, lessThan(100));
    expect(told, everyElement(0));

    await stage.scrollTo(90);
    expect(told.last, 90);
  });
}

void _coastingTests() {
  for (final (what, value, count) in [
    ('a new list value', 'b', 1),
    ('the frame', 'a', 2),
  ]) {
    testWidgets('a page that $what sends to its top while it still coasts '
        'stays there', (tester) async {
      final stage = PageStage(tester);
      Future<void> show(String value, int count) => stage.show(
        PageSpec(title: _title, listValue: value, body: [pageRows(2000)]),
        frame: (page) => PageFrameScope(toTopCount: count, child: page),
      );
      await show('a', 1);
      await tester.fling(rowAt(8), const Offset(0, -300), 4000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(stage.position.isScrollingNotifier.value, isTrue);
      expect(stage.offset, greaterThan(300));

      await show(value, count);
      await tester.pumpAndSettle();
      expect(stage.offset, 0);
    });
  }
}
