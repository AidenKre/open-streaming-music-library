import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/page_spec.dart';

import '../../helpers/app_fonts.dart';
import 'page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _besideExitTests();
}

const _top = Key('the top of the end');

void _besideExitTests() {
  testWidgets('the end of a header that is beside Back begins at the top of a '
      'wide page, and both take their presses', (tester) async {
    var presses = 0;
    final spec = PageSpec(
      exit: .back,
      headerEnd: SizedBox(
        key: _top,
        height: 200,
        child: Align(
          alignment: .topRight,
          child: Button(label: 'Tracks', onTap: () => presses++),
        ),
      ),
      headerEndIsBesideExit: true,
      body: [pageRows(3)],
    );
    final stage = PageStage(tester, size: wideWindow);
    await stage.show(spec);
    expect(tester.getTopLeft(find.byKey(_top)), Offset.zero);
    expect(
      tester.getRect(exitButton()).bottom,
      lessThan(tester.getBottomLeft(find.byKey(_top)).dy),
    );
    await tester.tap(find.bySemanticsLabel('Tracks'));
    expect(presses, 1);
    expect(exitButton().hitTestable(), findsOneWidget);
  });

  testWidgets('on compact it stands below Back all the same', (tester) async {
    final stage = PageStage(tester);
    await stage.show(
      PageSpec(
        exit: .back,
        headerEnd: const SizedBox(key: _top, height: 40),
        headerEndIsBesideExit: true,
        body: [pageRows(3)],
      ),
    );
    expect(
      tester.getTopLeft(find.byKey(_top)).dy,
      greaterThanOrEqualTo(tester.getRect(exitButton()).bottom),
    );
  });
}
