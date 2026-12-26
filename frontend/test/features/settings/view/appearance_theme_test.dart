import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/shell/app_root.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/typed_parts.dart';
import '../settings_harness.dart';
import 'settings_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _themeTests();
}

void _themeTests() {
  testWidgets('a theme that is chosen on the page draws the same page with its '
      'colours', (tester) async {
    final harness = SettingsHarness(ownAppearance: true);
    await pumpApp(
      tester,
      openSettings(),
      surface: compactWindow,
      wrap: (page, _) => UncontrolledProviderScope(
        container: harness.container,
        child: osmlApp(.dark, AppRoot(child: page)),
      ),
    );
    await tester.pumpAndSettle();
    final page = tester.element(find.byType(PageTemplate));
    expect(_titleColor(tester), OsmlTokens.dark.color(.text));

    await tester.tap(spokenPart('Change Theme'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Light'));
    await tester.pump();
    final write = harness.settings.writes.single;
    expect((write.setting, write.value), (Setting.theme, AppThemeChoice.light));
    write.succeed();
    await tester.pumpAndSettle();

    expect(tester.element(find.byType(PageTemplate)), same(page));
    expect(OsmlTheme.of(page), same(OsmlTokens.light));
    expect(_titleColor(tester), OsmlTokens.light.color(.text));
    expect(find.text('Light'), findsOneWidget);
    await teardownTree(tester);
  });
}

/// The colour that the title of the theme row is drawn in.
Color? _titleColor(WidgetTester tester) {
  final title = tester.renderObject<RenderParagraph>(
    find.descendant(
      of: find.byKey(settingsRowKey(Setting.theme.key)),
      matching: find.text('Theme', findRichText: true),
    ),
  );
  Color? color;
  title.text.visitChildren((span) {
    if (span is TextSpan && span.text != null) color = span.style?.color;
    return color == null;
  });
  return color ?? title.text.style?.color;
}
