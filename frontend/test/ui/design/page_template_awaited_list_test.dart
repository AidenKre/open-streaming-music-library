import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';

import '../../helpers/app_fonts.dart';
import 'page_stage.dart';

/// Fits every window.
const _loadingHeight = 300.0;

/// A page that has a list of 200 rows, or else a body [loadingHeight] high in
/// its place. It says how long the list is once it is there, so that its header
/// is then higher.
PageSpec _page({
  required bool isLoaded,
  double loadingHeight = _loadingHeight,
  PageStart? start,
  Object? listValue,
  bool Function()? onBack,
}) => PageSpec(
  title: PageTitle('Tracks', lineBelow: isLoaded ? '200 tracks' : null),
  start: start,
  listValue: listValue,
  onBack: onBack,
  awaitsList: !isLoaded,
  body: [
    if (isLoaded)
      pageRows(200)
    else
      SliverToBoxAdapter(child: SizedBox(height: loadingHeight)),
  ],
);

void main() {
  setUpAll(loadAppFonts);

  _landingTests();
  _givenUpTests();
  _awaitedAgainTests();
  _listValueTests();
}

void _landingTests() {
  testWidgets('a page has its kept offset with the first rows, and tells the '
      'frame no other one while it loads', (tester) async {
    final told = <double>[];
    final stage = PageStage(tester);
    Future<void> show({required bool isLoaded}) => stage.show(
      _page(isLoaded: isLoaded),
      frame: (page) =>
          PageFrameScope(startOffset: 1200, onOffset: told.add, child: page),
    );
    for (var frame = 0; frame < 3; frame++) {
      await show(isLoaded: false);
    }
    await show(isLoaded: true);
    expect(stage.offset, 1200);

    await tester.pumpAndSettle();
    expect(stage.offset, 1200);
    expect(told.toSet(), {1200});

    await stage.scrollTo(0);
    expect(told.last, 0);
  });

  testWidgets('a page that starts at a row has it at its top with the first '
      'rows, and never tells the frame that it is at the top', (tester) async {
    final told = <double>[];
    final stage = PageStage(tester);
    await stage.show(_page(isLoaded: true));
    final header = tester.getTopLeft(rowAt(0)).dy;
    final start = StartAtOffset(header + 40 * rowHeight);
    await stage.showOtherTab();
    Future<void> show({required bool isLoaded}) => stage.show(
      _page(isLoaded: isLoaded, start: start),
      frame: (page) => PageFrameScope(onOffset: told.add, child: page),
    );
    await show(isLoaded: false);
    await show(isLoaded: false);
    await show(isLoaded: true);

    expect(stage.firstRowSeen.row, 40);
    expect(tester.getTopLeft(rowAt(40)).dy, closeTo(0, 0.1));
    expect(told, isNot(contains(0)));
    expect(told.last, stage.offset);
  });
}

void _givenUpTests() {
  testWidgets('a page that is scrolled while it loads gives its place up', (
    tester,
  ) async {
    final told = <double>[];
    final stage = PageStage(tester);
    Future<void> show({required bool isLoaded}) => stage.show(
      _page(isLoaded: isLoaded, loadingHeight: 1500),
      frame: (page) =>
          PageFrameScope(startOffset: 1200, onOffset: told.add, child: page),
    );
    await show(isLoaded: false);
    expect(told.toSet(), {1200});

    await tester.drag(find.byType(PageTemplate), const Offset(0, -200));
    await tester.pumpAndSettle();
    final scrolled = told.last;
    expect(scrolled, inInclusiveRange(100, 300));

    await show(isLoaded: true);
    await tester.pumpAndSettle();
    expect(stage.offset, scrolled);
  });

  testWidgets('a page that is sent to its top while it loads stays there, and '
      'tells the frame at once', (tester) async {
    final told = <double>[];
    final stage = PageStage(tester);
    Future<void> show({required bool isLoaded, required int count}) =>
        stage.show(
          _page(isLoaded: isLoaded),
          frame: (page) => PageFrameScope(
            startOffset: 1200,
            onOffset: told.add,
            toTopCount: count,
            child: page,
          ),
        );
    await show(isLoaded: false, count: 1);
    await show(isLoaded: false, count: 2);
    expect(told.last, 0);

    await show(isLoaded: true, count: 2);
    await tester.pumpAndSettle();
    expect(stage.offset, 0);
  });
}

void _awaitedAgainTests() {
  testWidgets('a page whose list has to be loaded again is where it was once '
      'the list is back, and tells the frame no other place', (tester) async {
    final told = <double>[];
    final stage = PageStage(tester);
    Future<void> show({required bool isLoaded}) async {
      await stage.show(
        _page(isLoaded: isLoaded),
        frame: (page) => PageFrameScope(onOffset: told.add, child: page),
      );
      await tester.pumpAndSettle();
    }

    await show(isLoaded: true);
    await stage.scrollTo(1200);
    told.clear();

    await show(isLoaded: false);
    await show(isLoaded: true);
    expect(stage.offset, 1200);
    expect(told.toSet(), {1200});
  });
}

/// A page whose way back is through the lists it had, each of which may have to
/// be loaded again.
class _Lists {
  _Lists(this._tester) : _stage = PageStage(_tester);

  final WidgetTester _tester;
  final PageStage _stage;
  final _values = ['a'];
  bool isLoaded = false;

  /// What the frame was told last.
  double? told;

  String get shown => _values.last;
  bool get hasEarlier => _values.length > 1;
  double get offset => _stage.offset;

  Future<void> scrollTo(double offset) => _stage.scrollTo(offset);

  Future<void> load() {
    isLoaded = true;
    return show();
  }

  Future<void> open(String value, {required bool isLoaded}) {
    _values.add(value);
    this.isLoaded = isLoaded;
    return show();
  }

  Future<void> goBack({required bool isLoaded}) async {
    _isEarlierLoaded = isLoaded;
    await _tester.binding.handlePopRoute();
    await _tester.pumpAndSettle();
  }

  bool _isEarlierLoaded = false;

  Future<void> show() async {
    await _stage.show(_spec(), frame: _inFrame);
    await _tester.pumpAndSettle();
  }

  Widget _inFrame(Widget page) =>
      PageFrameScope(onOffset: (offset) => told = offset, child: page);

  PageSpec _spec() => _page(
    isLoaded: isLoaded,
    listValue: shown,
    onBack: () {
      _values.removeLast();
      isLoaded = _isEarlierLoaded;
      _stage.put(_spec(), frame: _inFrame);
      return true;
    },
  );
}

void _listValueTests() {
  testWidgets('over many steps a list that comes back is where it was left, '
      'or was to be, also when it has to be loaded again', (tester) async {
    final random = Random(11);
    final lists = _Lists(tester);
    await lists.show();
    final left = <String, double>{};
    var expected = 0.0;

    for (var step = 0; step < 120; step++) {
      switch (random.nextInt(4)) {
        case 0 when lists.isLoaded:
          expected = random.nextInt(3000).toDouble();
          await lists.scrollTo(expected);
        case 1:
          left[lists.shown] = expected;
          final others = ['a', 'b', 'c', 'd']..remove(lists.shown);
          expected = 0;
          await lists.open(
            others[random.nextInt(3)],
            isLoaded: random.nextBool(),
          );
        case 2 when lists.hasEarlier:
          left[lists.shown] = expected;
          await lists.goBack(isLoaded: random.nextBool());
          expected = left[lists.shown]!;
        case _:
          await lists.load();
      }
      expect(lists.told, expected, reason: 'step $step');
      if (lists.isLoaded) expect(lists.offset, expected, reason: 'step $step');
    }
  });
}
