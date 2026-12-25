import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_spec.dart';

import '../../helpers/app_fonts.dart';
import 'page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _smallTitleTests();
}

PageSpec _artist(String name) => PageSpec(
  title: PageTitle(name, kind: .small, isBesideExit: true),
  exit: .back,
  slimHead: PageSlimHead(title: name),
  body: [pageRows(100)],
);

void _smallTitleTests() {
  testWidgets('a small title is where the slim head has it, in the same '
      'letters, so that nothing changes when the page scrolls', (tester) async {
    final stage = PageStage(tester);
    await stage.show(_artist('Mira Velde'));
    final title = find.text('Mira Velde').hitTestable();
    final place = tester.getRect(title);
    final style = tester.widget<Text>(title).style;
    expect(place.left, greaterThan(tester.getRect(exitButton()).right));

    await stage.scrollTo(2000);
    expect(tester.getRect(title).topLeft, place.topLeft);
    expect(tester.widget<Text>(title).style, style);
  });

  testWidgets('a small title that is too long for its line is read whole at '
      'the top of the page', (tester) async {
    const name = 'The Philharmonic Orchestra of the North and its Friends';
    final stage = PageStage(tester);
    await stage.show(_artist(name));
    expect(tester.takeException(), isNull);
    final title = tester.renderObject<RenderBox>(find.text(name).hitTestable());
    expect(title.size.height, greaterThan(30));
    expect(
      title.localToGlobal(Offset.zero).dx + title.size.width,
      lessThanOrEqualTo(390),
    );
  });
}
