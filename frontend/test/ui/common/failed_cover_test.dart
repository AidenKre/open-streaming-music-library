// Printed covers whose picture was not reached, on more than one page.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/run_async_until.dart';
import 'cover_stage.dart';

const _green = Color(0xFF00FF00);

/// Cover 1 on the page [name], which is in sight or not.
Widget _page(String name, {required bool isInSight}) =>
    TickerMode(key: ValueKey(name), enabled: isInSight, child: const Cover(1));

Finder _coverOn(String page) =>
    find.descendant(of: find.byKey(ValueKey(page)), matching: coverOf(1));

extension on CoverStage {
  Future<void> untilLoads(WidgetTester tester, int count) => runAsyncUntil(
    tester,
    () => covers.loads.length == count,
    reason: 'load $count of the picture',
  );
}

void main() {
  setUpAll(loadAppFonts);

  _pagesTests();
}

void _pagesTests() {
  testWidgets('a printed cover that failed is drawn after the connection '
      'returned on the next page, and on the one where it failed when that is '
      'back in sight', (tester) async {
    final stage = CoverStage(tester, style: .asciiFullColor);
    await stage.show([_page('first', isInSight: true)]);
    await stage.untilLoads(tester, 1);
    await stage.fail(1);
    await stage.untilLook(_coverOn('first'), .placeholder);

    // A page that goes out of sight asks once more, still without a connection.
    await stage.show([_page('first', isInSight: false)]);
    await stage.untilLoads(tester, 2);
    await stage.fail(1);
    await stage.reconnect();
    await stage.show([
      _page('first', isInSight: false),
      _page('second', isInSight: true),
    ]);
    await stage.untilLoads(tester, 3);
    await stage.arrive(1, stripes());
    await stage.untilPrinting(1);
    stage.prints.finish(_green);
    await stage.untilLook(_coverOn('second'), .picture);
    await runAsyncUntil(
      tester,
      () => stage.covers.drawn.isNotEmpty,
      reason: 'the print to be stored',
    );

    await stage.show([
      _page('first', isInSight: true),
      _page('second', isInSight: false),
    ]);
    await stage.untilLook(_coverOn('first'), .picture);
    expect(stage.prints.seeds, [1]);
    expect(stage.covers.loads, hasLength(3));
  });

  testWidgets('a printed cover that failed once, without the connection going, '
      'is asked for anew where it is shown next', (tester) async {
    final stage = CoverStage(tester, style: .asciiFullColor);
    await stage.show([_page('first', isInSight: true)]);
    await stage.untilLoads(tester, 1);
    await stage.fail(1);
    await stage.untilLook(_coverOn('first'), .placeholder);

    await stage.show([
      _page('first', isInSight: true),
      _page('second', isInSight: true),
    ]);
    await stage.untilLoads(tester, 2);
    await stage.arrive(1, stripes());
    await stage.untilPrinting(1);
    stage.prints.finish(_green);
    await stage.untilLook(_coverOn('second'), .picture);
  });
}
