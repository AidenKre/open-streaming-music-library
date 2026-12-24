import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';

import '../../helpers/app_fonts.dart';
import 'page_stage.dart';

/// The ways a user asks to leave a page, each from a scroll offset.
final _waysBack = [
  (
    name: 'the Back button',
    offset: 0.0,
    ask: (WidgetTester tester) => tester.tap(exitButton()),
  ),
  (
    name: 'the Back button of the slim head',
    offset: 900.0,
    ask: (WidgetTester tester) => tester.tap(exitButton()),
  ),
  (
    name: "the system's back",
    offset: 0.0,
    ask: (WidgetTester tester) => tester.binding.handlePopRoute(),
  ),
  (
    name: 'Escape',
    offset: 0.0,
    ask: (WidgetTester tester) =>
        tester.sendKeyEvent(LogicalKeyboardKey.escape),
  ),
];

bool _isPageThere() => find.byType(PageTemplate).evaluate().isNotEmpty;

/// A page with [stepsBack] steps to do before it is left.
class _Steps {
  _Steps(this.stepsBack);

  int stepsBack;
  int asked = 0;

  late final spec = PageSpec(
    exit: .back,
    slimHead: const PageSlimHead(title: 'Salt and Signal'),
    onBack: () {
      asked++;
      if (stepsBack == 0) return false;
      stepsBack--;
      return true;
    },
    body: [pageRows(100)],
  );
}

void main() {
  setUpAll(loadAppFonts);

  _askingTests();
  _firstPageTests();
  _plainTests();
  _refusedTests();
  _refusedWithStepsTests();
  _swipeTests();
}

void _askingTests() {
  for (final (:name, :offset, :ask) in _waysBack) {
    testWidgets('$name asks the page once each time, and leaves it only when '
        'the page had nothing to do', (tester) async {
      final stage = PageStage(tester);
      final steps = _Steps(2);
      await stage.openOver(steps.spec);
      await stage.scrollTo(offset);

      for (final (asked, isThere) in [(1, true), (2, true), (3, false)]) {
        await ask(tester);
        await tester.pumpAndSettle();
        expect((steps.asked, _isPageThere()), (asked, isThere));
      }
      expect(find.text(PageStage.pageBelow), findsOneWidget);
    });
  }
}

void _firstPageTests() {
  testWidgets('the first page of a navigator is asked in the same way and is '
      'never left', (tester) async {
    for (final (:name, :offset, :ask) in _waysBack) {
      final stage = PageStage(tester);
      final steps = _Steps(1);
      await tester.pumpWidget(const SizedBox());
      await stage.show(steps.spec);
      await stage.scrollTo(offset);

      for (final asked in [1, 2]) {
        await ask(tester);
        await tester.pumpAndSettle();
        expect((steps.asked, _isPageThere()), (asked, true), reason: name);
      }
    }
  });
}

void _plainTests() {
  testWidgets('a page without steps of its own is left at once, with Back and '
      'with Close', (tester) async {
    for (final exit in PageExit.values) {
      final stage = PageStage(tester);
      await tester.pumpWidget(const SizedBox());
      await stage.openOver(PageSpec(exit: exit, body: [pageRows(3)]));
      expect(_isPageThere(), isTrue, reason: exit.label);

      await tester.tap(exitButton(exit));
      await tester.pumpAndSettle();
      expect(_isPageThere(), isFalse, reason: exit.label);
    }
  });
}

void _refusedTests() {
  testWidgets('a page stays when a part of it refuses the way back', (
    tester,
  ) async {
    for (final (:name, :offset, :ask) in _waysBack) {
      if (offset > 0) continue;
      final stage = PageStage(tester);
      await tester.pumpWidget(const SizedBox());
      await stage.openOver(
        PageSpec(
          exit: .back,
          body: [
            SliverToBoxAdapter(
              child: PopScope(canPop: false, child: pageRow(0)),
            ),
          ],
        ),
      );

      await ask(tester);
      await tester.pumpAndSettle();
      expect(_isPageThere(), isTrue, reason: name);
    }
  });
}

void _refusedWithStepsTests() {
  testWidgets('a page that has no step left stays while a part of it refuses, '
      'which hears of each way back once, and is left after that', (
    tester,
  ) async {
    for (final (:name, :offset, :ask) in _waysBack) {
      if (offset > 0) continue;
      final stage = PageStage(tester);
      final heard = <bool>[];
      PageSpec spec({required bool mayLeave}) => PageSpec(
        exit: .back,
        onBack: () => false,
        body: [
          SliverToBoxAdapter(
            child: PopScope(
              canPop: mayLeave,
              onPopInvokedWithResult: (didPop, _) => heard.add(didPop),
              child: pageRow(0),
            ),
          ),
        ],
      );
      await tester.pumpWidget(const SizedBox());
      await stage.openOver(spec(mayLeave: false));

      for (final times in [1, 2]) {
        await ask(tester);
        await tester.pumpAndSettle();
        expect(_isPageThere(), isTrue, reason: name);
        expect(heard, List.filled(times, false), reason: name);
      }

      await stage.show(spec(mayLeave: true));
      await ask(tester);
      await tester.pumpAndSettle();
      expect(_isPageThere(), isFalse, reason: name);
      expect(find.text(PageStage.pageBelow), findsOneWidget, reason: name);
    }
  });
}

void _swipeTests() {
  testWidgets('the swipe that leaves a page is off only while the page has a '
      'step to do, and after the last one the page is left at once', (
    tester,
  ) async {
    final stage = PageStage(tester);
    var isInSection = false;
    PageSpec spec() => PageSpec(
      exit: .back,
      onBack: !isInSection
          ? null
          : () {
              isInSection = false;
              stage.put(spec());
              return true;
            },
      body: [pageRows(3)],
    );
    final route = await stage.openOver(spec());
    expect(route.popGestureEnabled, isTrue);

    isInSection = true;
    await stage.show(spec());
    expect(route.popGestureEnabled, isFalse);

    await tester.tap(exitButton());
    await tester.pumpAndSettle();
    expect((isInSection, _isPageThere()), (false, true));
    expect(route.popGestureEnabled, isTrue);

    await tester.tap(exitButton());
    await tester.pumpAndSettle();
    expect(_isPageThere(), isFalse);
  });
}
