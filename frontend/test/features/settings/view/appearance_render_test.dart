import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_themes.dart';
import '../../../ui/shell/sample_app_frame.dart';
import '../settings_harness.dart';
import 'settings_page_stage.dart';
import 'settings_samples.dart';

/// Appearance as the app makes it, among the sample content of the approved
/// pages.
void main() {
  setUpAll(loadAppFonts);

  _phoneTests();
  _wideTests();
  _stateTests();
}

/// The page of the approved pictures with the rows that [settings] make, which
/// stand below the approved row of the cover style, and whether it then rains.
Future<({SettingsState state, bool rains})> _pageOf(
  AppSettings settings, {
  required bool isWide,
  required bool systemReducesMotion,
}) async {
  final page = SettingsHarness(
    ownAppearance: true,
    settings: settings,
    overrides: [
      systemReduceMotionProvider.overrideWithBuild(
        (_, _) => systemReducesMotion,
      ),
    ],
  );
  await page.load();
  await page.container.pump();
  final state = settingsState({
    for (final SettingsSectionState(:section, :rows) in approvedSettings(
      isWide: isWide,
    ).sections)
      section: section == .appearance
          ? [rows.first, ...page.state.sections.single.rows]
          : rows,
  });
  return (state: state, rains: page.container.read(allowedMotionProvider).rain);
}

Future<void> _draw(
  WidgetTester tester,
  AppSettings settings, {
  required String name,
  required bool isWide,
  String theme = 'dark',
  bool systemReducesMotion = false,
  bool isQueueOpen = false,
  required void Function() expectDrawn,
}) async {
  final drawn = await tester.runAsync(
    () => _pageOf(
      settings.withValue(
        Setting.theme,
        theme == 'light' ? AppThemeChoice.light : AppThemeChoice.dark,
      ),
      isWide: isWide,
      systemReducesMotion: systemReducesMotion,
    ),
  );
  await drawInSampleFrame(
    tester,
    openSettings(),
    page: 'settings_appearance',
    name: name,
    tab: .home,
    overrides: [
      ...settingsFakes(drawn!.state),
      navigationProvider.overrideWithBuild(
        (_, _) => const NavigationState(
          tab: .home,
          stacks: {
            .home: [OpenSettings()],
          },
        ),
      ),
    ],
    windows: [isWide ? wideWindow : compactWindow],
    theme: theme,
    isQueueOpen: isQueueOpen,
    rains: drawn.rains,
    prepare: (_) async {
      if (!isWide || isQueueOpen) await _pressAppearance(tester);
    },
    expectDrawn: (_) => expectDrawn(),
  );
}

/// Shows the section. The rain never stands still, so nothing waits for that.
Future<void> _pressAppearance(WidgetTester tester) async {
  final name = sectionName(.appearance);
  await tester.ensureVisible(name);
  await tester.pump();
  await tester.tap(name);
  await tester.pump();
  await tester.pump();
}

const _defaults = AppSettings();
final _reduced = _defaults.withValue(Setting.reduceMotion, true);
final _saving = _defaults.withValue(Setting.batterySaver, true);

/// Whether the row of [setting] stands on the paper of a picked row.
void _expectMarked(
  WidgetTester tester,
  Setting<bool> setting,
  String theme, {
  required bool isMarked,
}) {
  final marked = paints
    ..path(color: osmlThemes[theme]!.color(OsmlColor.selection));
  expect(
    find.byKey(settingsRowKey(setting.key)),
    isMarked ? marked : isNot(marked),
    reason: setting.name,
  );
}

void _phoneTests() {
  for (final theme in osmlThemes.keys) {
    for (final (name, settings) in [
      ('ready', _defaults),
      ('reduced', _reduced),
    ]) {
      testWidgets('on a phone the drawn rows keep their places above the '
          'others, $name, in the $theme theme', (tester) async {
        await _draw(
          tester,
          settings,
          name: '${name}_$theme',
          isWide: false,
          theme: theme,
          expectDrawn: () {
            expect(markedSections(tester), ['Appearance']);
            expectTextsAt(tester, const {
              'APPEARANCE': Offset(18, 170),
              'Cover style': Offset(20, 206),
              'Reduce motion': Offset(20, 260),
              'Stops drift and moving bars': Offset(20, 281),
              'Theme': Offset(20, 314),
            });
            _expectMarked(
              tester,
              .reduceMotion,
              theme,
              isMarked: name == 'reduced',
            );
            _expectMarked(tester, .rain, theme, isMarked: false);
          },
        );
      });
    }
  }
}

void _wideTests() {
  for (final theme in osmlThemes.keys) {
    for (final (name, settings) in [
      ('ready', _defaults),
      ('reduced', _reduced),
    ]) {
      testWidgets('on a wide layout the drawn rows keep their places above the '
          'others, $name, in the $theme theme', (tester) async {
        await _draw(
          tester,
          settings,
          name: '${name}_$theme',
          isWide: true,
          theme: theme,
          expectDrawn: () {
            expectTextsAt(tester, const {
              'APPEARANCE': Offset(798, 86),
              'Cover style': Offset(800, 122),
              'Reduce motion': Offset(800, 176),
              'Stops the drift and the moving bars': Offset(800, 197),
              'Theme': Offset(800, 230),
            });
            expectButtonsAt(tester, const {
              'Change Theme': Rect.fromLTWH(1122, 228, 118, 44),
            });
            _expectMarked(
              tester,
              .reduceMotion,
              theme,
              isMarked: name == 'reduced',
            );
            _expectMarked(tester, .rain, theme, isMarked: false);
          },
        );
      });
    }
  }

  testWidgets('beside the docked queue', (tester) async {
    await _draw(
      tester,
      _defaults,
      name: 'ready_docked',
      isWide: true,
      isQueueOpen: true,
      expectDrawn: () =>
          expect(find.bySemanticsLabel('Change Theme'), findsOneWidget),
    );
  });
}

/// What holds rows back, by the name of its picture, and what they then say.
final _states = [
  (
    name: 'forced',
    settings: _defaults,
    bySystem: true,
    texts: ['Turned on in system settings.', 'Off while Reduce motion is on.'],
  ),
  (
    name: 'saving',
    settings: _saving,
    bySystem: false,
    texts: ['Off while Battery saver is on.'],
  ),
];

void _stateTests() {
  for (final (:name, :settings, :bySystem, :texts) in _states) {
    void expectDrawn(WidgetTester tester) {
      for (final text in texts) {
        expect(find.text(text).hitTestable(), findsOneWidget);
      }
      _expectMarked(tester, .reduceMotion, 'dark', isMarked: bySystem);
      _expectMarked(tester, .batterySaver, 'dark', isMarked: !bySystem);
      _expectMarked(tester, .rain, 'dark', isMarked: false);
    }

    for (final isWide in const [false, true]) {
      testWidgets(
        '$name, ${isWide ? 'wide' : 'on a phone'}',
        (tester) => _draw(
          tester,
          settings,
          name: name,
          isWide: isWide,
          systemReducesMotion: bySystem,
          expectDrawn: () => expectDrawn(tester),
        ),
      );
    }
  }
}
