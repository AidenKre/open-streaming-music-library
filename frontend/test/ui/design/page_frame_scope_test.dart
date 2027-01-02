import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';

void main() {
  _placeTests();
  _turnTests();
  _moveTests();
  _inViewTests();
  _rebuildTests();
  _nestedScopeTests();
  _scrollbarTests();
  _reportTests();
  _noneTests();
}

/// A frame with a bar above its pages. Only the pages rebuild when they
/// change, after the bar was built.
class _Frame {
  _Frame(this._tester) {
    addTearDown(_pages.dispose);
  }

  final WidgetTester _tester;
  final _place = BottomSlotPlace();
  final _pages = ValueNotifier<List<Widget>>(const []);

  Future<void> open({bool withBar = true}) => _tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: [
          if (withBar)
            BottomSlotView(place: _place, empty: const Text('mini player')),
          Expanded(
            child: PageFrameScope(
              place: _place,
              child: ValueListenableBuilder(
                valueListenable: _pages,
                builder: (_, pages, _) => Stack(children: pages),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  /// Shows [pages], the last one on top, and draws one frame.
  Future<void> show(List<Widget> pages) {
    _pages.value = pages;
    return _tester.pump();
  }

  /// The texts in the bar.
  List<String?> get bar => [
    for (final text in _tester.widgetList<Text>(
      find.descendant(
        of: find.byType(BottomSlotView),
        matching: find.byType(Text),
      ),
    ))
      text.data,
  ];
}

Widget _page(String name, {required String? slot}) => PageBottomSlot(
  key: ValueKey(name),
  slot: slot == null ? null : Text(slot),
  child: const SizedBox(),
);

/// Shows the label it was first given.
class _FirstLabel extends StatefulWidget {
  const _FirstLabel(this.label);

  final String label;

  @override
  State<_FirstLabel> createState() => _FirstLabelState();
}

class _FirstLabelState extends State<_FirstLabel> {
  late final _first = widget.label;

  @override
  Widget build(BuildContext context) => Text(_first);
}

void _placeTests() {
  testWidgets('the bar shows what the page gives, in the same frame', (
    tester,
  ) async {
    final frame = _Frame(tester);
    await frame.open();
    expect(frame.bar, ['mini player']);

    await frame.show([_page('album', slot: '1 selected')]);
    expect(frame.bar, ['1 selected']);

    await frame.show([_page('album', slot: '2 selected')]);
    expect(frame.bar, ['2 selected']);

    await frame.show([_page('album', slot: null)]);
    expect(frame.bar, ['mini player']);
  });

  testWidgets('what a page gave is gone in the frame in which it leaves', (
    tester,
  ) async {
    final frame = _Frame(tester);
    await frame.open();
    await frame.show([_page('album', slot: 'select bar')]);
    expect(frame.bar, ['select bar']);

    await frame.show([]);
    expect(frame.bar, ['mini player']);
  });

  testWidgets('a bar that comes back shows what is given by then', (
    tester,
  ) async {
    final frame = _Frame(tester);
    await frame.open(withBar: false);
    await frame.show([_page('album', slot: 'select bar')]);

    await frame.open();
    expect(frame.bar, ['select bar']);

    await frame.open(withBar: false);
    await frame.show([]);
    await frame.open();
    expect(frame.bar, ['mini player']);
  });

  testWidgets('a bar that turns to another place follows that one', (
    tester,
  ) async {
    final first = BottomSlotPlace();
    final second = BottomSlotPlace();
    final pages = ValueNotifier<Widget>(_page('album', slot: 'select bar'));
    addTearDown(pages.dispose);
    Future<void> open(BottomSlotPlace shown) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: [
            BottomSlotView(place: shown, empty: const Text('mini player')),
            PageFrameScope(
              place: second,
              child: ValueListenableBuilder(
                valueListenable: pages,
                builder: (_, page, _) => page,
              ),
            ),
          ],
        ),
      ),
    );

    await open(first);
    expect(find.text('mini player'), findsOneWidget);

    await open(second);
    expect(find.text('select bar'), findsOneWidget);

    pages.value = const SizedBox();
    await tester.pump();
    expect(find.text('mini player'), findsOneWidget);
    expect(find.text('select bar'), findsNothing);
  });
}

void _turnTests() {
  testWidgets('the upper page has the bar until it leaves, then the lower', (
    tester,
  ) async {
    final frame = _Frame(tester);
    await frame.open();
    final upper = _page('upper', slot: 'upper bar');

    await frame.show([_page('lower', slot: 'lower bar'), upper]);
    expect(frame.bar, ['upper bar']);

    await frame.show([_page('lower', slot: 'changed below'), upper]);
    expect(frame.bar, ['upper bar']);

    await frame.show([_page('lower', slot: 'changed below')]);
    expect(frame.bar, ['changed below']);
  });

  testWidgets('the widgets of two pages share no state', (tester) async {
    final frame = _Frame(tester);
    await frame.open();
    Widget page(String name, String label) => PageBottomSlot(
      key: ValueKey(name),
      slot: _FirstLabel(label),
      child: const SizedBox(),
    );
    final lower = page('lower', 'lower bar');

    await frame.show([lower]);
    await frame.show([lower, page('upper', 'upper bar')]);
    expect(frame.bar, ['upper bar']);

    await frame.show([lower, page('upper', 'changed')]);
    expect(frame.bar, ['upper bar'], reason: 'one page keeps its state');

    await frame.show([lower]);
    expect(frame.bar, ['lower bar']);
  });

  testWidgets('over many steps the bar is that of the last page that gave '
      'one and is still there', (tester) async {
    final random = Random(7);
    final frame = _Frame(tester);
    await frame.open();
    final open = <String>[];
    // In the order in which they were given; a new text keeps its turn.
    final given = <String, String>{};

    for (var step = 0; step < 200; step++) {
      final action = open.isEmpty ? 0 : random.nextInt(5);
      if (action <= 1 && open.length < 6) {
        open.insert(random.nextInt(open.length + 1), 'page $step');
        given['page $step'] = 'opened at $step';
      } else {
        final page = open[random.nextInt(open.length)];
        switch (action) {
          case 2:
            given[page] = 'changed at $step';
          case 3:
            given.remove(page);
          default:
            open.remove(page);
            given.remove(page);
        }
      }
      await frame.show([
        for (final page in open) _page(page, slot: given[page]),
      ]);
      expect(frame.bar, [
        given.values.lastOrNull ?? 'mini player',
      ], reason: 'step $step');
    }
  });
}

void _moveTests() {
  testWidgets('a page that moves in the tree keeps its widget in the bar', (
    tester,
  ) async {
    final frame = _Frame(tester);
    await frame.open();
    final page = PageBottomSlot(
      key: GlobalKey(),
      slot: const Text('select bar'),
      child: const SizedBox(),
    );

    await frame.show([page]);
    await frame.show([Center(child: page)]);
    expect(frame.bar, ['select bar']);

    await frame.show([]);
    expect(frame.bar, ['mini player']);
  });

  testWidgets('a page whose scope turns to another place takes its widget '
      'there', (tester) async {
    final frame = _Frame(tester);
    await frame.open();
    final hidden = BottomSlotPlace();
    final page = _page('album', slot: 'select bar');

    await frame.show([PageFrameScope(child: page)]);
    expect(frame.bar, ['select bar']);

    await frame.show([PageFrameScope(place: hidden, child: page)]);
    expect(frame.bar, ['mini player']);

    await frame.show([PageFrameScope(child: page)]);
    expect(frame.bar, ['select bar']);
  });

  testWidgets('a covered page that moves in the tree does not take the bar', (
    tester,
  ) async {
    final frame = _Frame(tester);
    await frame.open();
    final lower = PageBottomSlot(
      key: GlobalKey(),
      slot: const Text('lower bar'),
      child: const SizedBox(),
    );
    final upper = _page('upper', slot: 'upper bar');

    await frame.show([lower, upper]);
    await frame.show([Center(child: lower), upper]);
    expect(frame.bar, ['upper bar']);

    await frame.show([Center(child: lower)]);
    expect(frame.bar, ['lower bar']);
  });
}

void _inViewTests() {
  testWidgets('the nearest scope that says whether the page is in view decides '
      'whether its widget is in the bar', (tester) async {
    final frame = _Frame(tester);
    await frame.open();
    final page = _page('album', slot: 'select bar');

    for (final (outer, inner, isShown) in [
      (null, null, true),
      (false, null, false),
      (true, null, true),
      (true, false, false),
      (false, true, true),
    ]) {
      await frame.show([
        PageFrameScope(
          isInView: outer,
          child: PageFrameScope(isInView: inner, child: page),
        ),
      ]);
      expect(frame.bar, [
        isShown ? 'select bar' : 'mini player',
      ], reason: 'outer: $outer, inner: $inner');
    }
  });
}

/// The builds of three pages, each of which reads one part of the scope.
class _Readers {
  final _builds = <(String, Object?)>[];

  late final Widget pages = Stack(
    textDirection: TextDirection.ltr,
    children: [
      _reader('offset', PageFrameScope.startOffsetOf),
      _reader('count', PageFrameScope.toTopCountOf),
      _reader('bell', PageFrameScope.bellOf),
    ],
  );

  Widget _reader(String part, Object? Function(BuildContext) read) => Builder(
    builder: (context) {
      _builds.add((part, read(context)));
      return const SizedBox();
    },
  );

  /// The builds since the last call.
  List<(String, Object?)> takeBuilds() {
    final builds = [..._builds];
    _builds.clear();
    return builds;
  }
}

const _bell = SizedBox(width: 1);
const _otherBell = SizedBox(width: 2);

void _rebuildTests() {
  testWidgets('a change rebuilds only the pages that read that part', (
    tester,
  ) async {
    final readers = _Readers();
    Future<List<(String, Object?)>> buildsWith({
      required double offset,
      required int count,
      required Widget? bell,
    }) async {
      await tester.pumpWidget(
        PageFrameScope(
          place: BottomSlotPlace(),
          startOffset: offset,
          onOffset: (_) {},
          toTopCount: count,
          bell: bell,
          child: readers.pages,
        ),
      );
      return readers.takeBuilds();
    }

    expect(await buildsWith(offset: 40, count: 3, bell: _bell), [
      ('offset', 40.0),
      ('count', 3),
      ('bell', _bell),
    ]);
    expect(await buildsWith(offset: 40, count: 3, bell: _bell), isEmpty);
    expect(await buildsWith(offset: 90, count: 3, bell: _bell), [
      ('offset', 90.0),
    ]);
    expect(await buildsWith(offset: 90, count: 3, bell: _otherBell), [
      ('bell', _otherBell),
    ]);
    expect(await buildsWith(offset: 90, count: 4, bell: _otherBell), [
      ('count', 4),
    ]);
    expect(await buildsWith(offset: 90, count: 4, bell: null), [
      ('bell', null),
    ]);
  });
}

void _nestedScopeTests() {
  testWidgets('a part that the inner scope leaves out is the outer one\'s', (
    tester,
  ) async {
    final readers = _Readers();
    final inner = PageFrameScope(startOffset: 40, child: readers.pages);
    Future<List<(String, Object?)>> buildsWith({
      required double outerOffset,
      required Widget bell,
    }) async {
      await tester.pumpWidget(
        PageFrameScope(
          startOffset: outerOffset,
          toTopCount: 3,
          bell: bell,
          child: inner,
        ),
      );
      return readers.takeBuilds();
    }

    expect(await buildsWith(outerOffset: 7, bell: _bell), [
      ('offset', 40.0),
      ('count', 3),
      ('bell', _bell),
    ]);
    expect(await buildsWith(outerOffset: 7, bell: _otherBell), [
      ('bell', _otherBell),
    ]);
    expect(await buildsWith(outerOffset: 8, bell: _otherBell), isEmpty);
  });

  testWidgets('an inner scope without an offset has that of the outer one', (
    tester,
  ) async {
    final readers = _Readers();
    final inner = PageFrameScope(toTopCount: 5, child: readers.pages);

    await tester.pumpWidget(
      PageFrameScope(startOffset: 40, toTopCount: 3, bell: _bell, child: inner),
    );
    expect(readers.takeBuilds(), [
      ('offset', 40.0),
      ('count', 5),
      ('bell', _bell),
    ]);

    await tester.pumpWidget(
      PageFrameScope(startOffset: 90, toTopCount: 3, bell: _bell, child: inner),
    );
    expect(readers.takeBuilds(), [('offset', 90.0)]);
  });
}

void _scrollbarTests() {
  testWidgets('whether the scrollbar shows is told by the nearest scope that '
      'says it, and is false without one', (tester) async {
    bool? read;
    final page = Builder(
      builder: (context) {
        read = PageFrameScope.showsScrollbarOf(context);
        return const SizedBox();
      },
    );
    final silent = PageFrameScope(startOffset: 40, child: page);
    final hiding = PageFrameScope(showsScrollbar: false, child: page);
    // A page is built again only where the answer changes.
    Future<bool?> readIn(Widget scope) async {
      await tester.pumpWidget(scope);
      return read;
    }

    expect(await readIn(silent), isFalse);
    expect(
      await readIn(PageFrameScope(showsScrollbar: true, child: silent)),
      isTrue,
    );
    expect(
      await readIn(PageFrameScope(showsScrollbar: false, child: silent)),
      isFalse,
    );
    expect(
      await readIn(PageFrameScope(showsScrollbar: true, child: hiding)),
      isFalse,
    );
  });
}

void _reportTests() {
  testWidgets('an offset is reported to the nearest callback, the one given '
      'last', (tester) async {
    final heard = <(String, double)>[];
    var builds = 0;
    late BuildContext page;
    final child = Builder(
      builder: (context) {
        builds++;
        page = context;
        return const SizedBox();
      },
    );
    Future<void> pump({required String outer, String? inner}) =>
        tester.pumpWidget(
          PageFrameScope(
            onOffset: (offset) => heard.add((outer, offset)),
            child: PageFrameScope(
              onOffset: inner == null
                  ? null
                  : (offset) => heard.add((inner, offset)),
              child: child,
            ),
          ),
        );

    await pump(outer: 'frame');
    PageFrameScope.reportOffset(page, 10);
    await pump(outer: 'later frame');
    PageFrameScope.reportOffset(page, 20);
    await pump(outer: 'later frame', inner: 'tab');
    PageFrameScope.reportOffset(page, 30);

    expect(heard, [('frame', 10.0), ('later frame', 20.0), ('tab', 30.0)]);
    expect(builds, 1);
  });
}

void _noneTests() {
  final frames = <String, Widget Function(Widget page)>{
    'without a scope': (page) => page,
    'under a scope that gives nothing': (page) => PageFrameScope(child: page),
  };
  for (final MapEntry(key: where, value: wrap) in frames.entries) {
    testWidgets('$where every part is null and a page works', (tester) async {
      late List<Object?> parts;
      await tester.pumpWidget(
        wrap(
          PageBottomSlot(
            slot: const Text('select bar', textDirection: TextDirection.ltr),
            child: Builder(
              builder: (context) {
                parts = [
                  PageFrameScope.placeOf(context),
                  PageFrameScope.startOffsetOf(context),
                  PageFrameScope.toTopCountOf(context),
                  PageFrameScope.bellOf(context),
                ];
                return const Text('page', textDirection: TextDirection.ltr);
              },
            ),
          ),
        ),
      );
      PageFrameScope.reportOffset(tester.element(find.text('page')), 40);

      expect(parts, [null, null, null, null]);
      expect(find.text('select bar'), findsNothing);
    });
  }
}
