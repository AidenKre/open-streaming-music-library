import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/tab_strip.dart';

import '../../helpers/app_fonts.dart';
import 'choosing.dart';
import 'print_piece.dart';

void main() {
  setUpAll(loadAppFonts);

  _glideTests();
  _movedGoalTests();
  _overtakenGlideTests();
}

void _movedGoalTests() {
  testWidgets('a glide to the chosen tab goes on to where a count moves it', (
    tester,
  ) async {
    Future<void> show(String chosen, {int? count}) async {
      await pumpPiece(
        tester,
        OsmlMotion(
          allowed: true,
          child: TabStrip<String>(
            margin: 14,
            tabs: [
              StripTab('a', label: 'Artists', count: count),
              const StripTab('b', label: 'Albums'),
              const StripTab('c', label: 'Singles'),
            ],
            chosen: chosen,
            onChosen: (_) {},
          ),
        ),
        width: 200,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    double right() => tester.getRect(targetNamed('Singles')).right;
    const inView = pieceMargin + 200 - 17;

    await show('a');
    await show('c');
    expect(right(), greaterThan(inView + 1));
    await show('c', count: 3);
    expect(right(), greaterThan(inView + 1));
    await tester.pumpAndSettle();
    expect(right(), closeTo(inView, 0.5));
  });
}

/// A strip 200 px wide that may glide, [passed] after its new frame.
Future<void> _showStrip(
  WidgetTester tester,
  String chosen,
  List<StripTab<String>> tabs, {
  TabStripLook look = .plain,
  required Duration passed,
}) async {
  await pumpPiece(
    tester,
    OsmlMotion(
      allowed: true,
      child: TabStrip<String>(
        margin: 14,
        look: look,
        tabs: tabs,
        chosen: chosen,
        onChosen: (_) {},
      ),
    ),
    width: 200,
  );
  await tester.pump();
  await tester.pump(passed);
}

void _overtakenGlideTests() {
  testWidgets('a tab in view that is chosen during a glide to another one '
      'stops it and stays in view', (tester) async {
    const tabs = [
      StripTab('d', label: 'Day'),
      StripTab('w', label: 'Week'),
      StripTab('m', label: 'Month'),
      StripTab('y', label: 'Year'),
      StripTab('a', label: 'All time'),
    ];
    Future<void> show(String chosen) => _showStrip(
      tester,
      chosen,
      tabs,
      look: .framed,
      passed: const Duration(milliseconds: 10),
    );
    double left() => tester.getRect(targetNamed('Week')).left;

    await show('d');
    final atRest = left();
    await show('a');
    final onTheWay = left();
    expect(onTheWay, inExclusiveRange(pieceMargin + 14, atRest));

    await show('w');
    await tester.pumpAndSettle();
    expect(left(), greaterThanOrEqualTo(pieceMargin + 14));
    expect(left(), lessThanOrEqualTo(onTheWay));
  });

  testWidgets('a glide that begins with a new count goes on to where the next '
      'count moves its tab', (tester) async {
    Future<void> show(String chosen, {int? count}) =>
        _showStrip(tester, chosen, [
          StripTab('a', label: 'Artists', count: count),
          const StripTab('b', label: 'Albums'),
          const StripTab('c', label: 'Singles'),
        ], passed: const Duration(milliseconds: 30));
    double right() => tester.getRect(targetNamed('Singles')).right;
    const inView = pieceMargin + 200 - 17;

    await show('a');
    await show('c', count: 3);
    expect(right(), greaterThan(inView + 1));
    await show('c', count: 30000);
    await tester.pumpAndSettle();
    expect(right(), closeTo(inView, 0.5));
  });
}

void _glideTests() {
  for (final allowed in [true, false]) {
    testWidgets('a strip ${allowed ? 'glides' : 'goes at once'} to the tab '
        'that becomes the chosen one while motion is '
        '${allowed ? '' : 'not '}allowed', (tester) async {
      Future<double> show(String chosen) async {
        await pumpPiece(
          tester,
          OsmlMotion(
            allowed: allowed,
            child: TabStrip<String>(
              margin: 14,
              tabs: const [
                StripTab('a', label: 'Artists'),
                StripTab('b', label: 'Albums'),
                StripTab('c', label: 'Singles'),
              ],
              chosen: chosen,
              onChosen: (_) {},
            ),
          ),
          width: 200,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        return tester.getRect(targetNamed('Singles')).right;
      }

      final before = await show('a');
      final onTheWay = await show('c');
      await tester.pumpAndSettle();
      final after = tester.getRect(targetNamed('Singles')).right;

      expect(after, closeTo(pieceMargin + 200 - 17, 0.5));
      expect(onTheWay, allowed ? inExclusiveRange(after, before) : after);
    });
  }
}
