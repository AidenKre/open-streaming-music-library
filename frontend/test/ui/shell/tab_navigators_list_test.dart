import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/album_destination.dart';
import '../../helpers/app_fonts.dart';
import '../design/page_stage.dart';
import 'tab_navigators_harness.dart';

void main() {
  setUpAll(loadAppFonts);

  _keptPlaceTests();
}

/// A page of 200 rows that show what [list] says.
Widget _pageOf(ValueNotifier<String> list) => OsmlTheme(
  tokens: OsmlTokens.dark,
  child: ValueListenableBuilder(
    valueListenable: list,
    builder: (_, list, _) => PageTemplate(
      PageSpec(
        title: const PageTitle('Library'),
        listValue: list,
        body: [pageRows(200)],
      ),
    ),
  ),
);

void _keptPlaceTests() {
  for (final (what, isRoot) in [('root', true), ('page above it', false)]) {
    testWidgets('the $what of a tab that was left far down is there again with '
        'the same list, and at its top with one it was given meanwhile', (
      tester,
    ) async {
      final list = ValueNotifier('artists');
      addTearDown(list.dispose);
      final page = _pageOf(list);
      final harness = TabsHarness(
        tester,
        roots: {if (isRoot) .library: page},
        pages: {albumDestination(1): page},
      );
      final stage = PageStage(tester);
      Future<void> goTo(ShellTab tab) {
        harness.commands.selectTab(tab);
        return harness.show();
      }

      harness.commands.selectTab(.library);
      if (!isRoot) harness.commands.open(albumDestination(1));
      await harness.show();
      expect(stage.offset, 0);
      await stage.scrollTo(4000);

      await goTo(.home);
      expect(rowAt(0), findsNothing);
      await goTo(.library);
      expect(stage.offset, 4000);

      await goTo(.home);
      list.value = 'albums';
      await goTo(.library);
      expect(stage.offset, 0);

      // The place is that of the list it was scrolled in.
      await goTo(.home);
      list.value = 'artists';
      await goTo(.library);
      expect(stage.offset, 0);

      // A list that is changed on screen takes its own place along.
      await stage.scrollTo(4000);
      list.value = 'albums';
      await harness.show();
      await stage.scrollTo(700);
      await goTo(.home);
      await goTo(.library);
      expect(stage.offset, 700);
    });
  }
}
