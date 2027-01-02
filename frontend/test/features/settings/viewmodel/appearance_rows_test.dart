// The rows of Appearance: what they show, what they store and what holds.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/settings_service.dart';

import '../settings_harness.dart';

const _defaults = AppSettings();

const _bySystem = 'Turned on in system settings.';
const _whileReduced = 'Off while Reduce motion is on.';
const _whileSaving = 'Off while Battery saver is on.';

void main() {
  final dispatcher =
      TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher;
  tearDown(dispatcher.clearAccessibilityFeaturesTestValue);

  _shownTests();
  _themeTests();
  _rainTests();
  _systemTests();
  _manyChangesTest();
  _searchTest();
}

Future<SettingsHarness> _pageWith({
  FutureOr<AppSettings> settings = _defaults,
  Map<SettingsSection, List<SettingsRow>> contributed = const {},
}) async {
  final page = SettingsHarness(
    ownAppearance: true,
    settings: settings,
    rows: contributed,
  );
  await page.load();
  return page;
}

extension on SettingsHarness {
  SwitchControl switchOf(Setting<bool> setting) =>
      controlOf(setting.key) as SwitchControl;

  AppSettings get stored => container.read(settingsProvider).requireValue;

  bool get allowsRain => container.read(allowedMotionProvider).rain;

  /// Turns the row of [setting] over and lets it be stored.
  Future<void> turnOver(Setting<bool> setting) async {
    commands.toggle(setting.key);
    settings.writes.last.succeed();
    await container.pump();
  }

  /// The reduce-motion setting of the operating system changes.
  Future<void> systemReducesMotion({required bool isOn}) async {
    TestWidgetsFlutterBinding
        .instance
        .platformDispatcher
        .accessibilityFeaturesTestValue = FakeAccessibilityFeatures(
      reduceMotion: isOn,
    );
    container
        .read(systemReduceMotionProvider.notifier)
        .accessibilityFeaturesChanged();
    await container.pump();
  }
}

void _shownTests() {
  test('the rows of a feature come first, then reduce motion, the theme, the '
      'rain and the battery saver, as they are stored', () async {
    final page = await _pageWith(
      contributed: const {
        SettingsSection.appearance: [
          LinkRow(
            id: 'coverStyle',
            title: 'Cover style',
            destination: OpenDownloads(),
          ),
        ],
      },
      settings: _defaults.withValue(Setting.theme, AppThemeChoice.light),
    );

    final section = page.state.sections.single;
    expect(section.section, SettingsSection.appearance);
    expect(section.rows, [
      const SettingsRowState(
        id: 'coverStyle',
        title: 'Cover style',
        control: LinkControl(),
      ),
      const SettingsRowState(
        id: 'settings.reduceMotion',
        title: 'Reduce motion',
        subtitle: 'Stops the rain and the moving bars',
        compactSubtitle: 'Stops rain and moving bars',
        control: SwitchControl(isOn: false),
      ),
      SettingsRowState(
        id: 'settings.theme',
        title: 'Theme',
        control: ChoiceControl(labels: const ['Dark', 'Light'], chosenIndex: 1),
      ),
      const SettingsRowState(
        id: 'settings.rain',
        title: 'Rain',
        subtitle: 'Falls behind every page',
        control: SwitchControl(isOn: true),
      ),
      const SettingsRowState(
        id: 'settings.batterySaver',
        title: 'Battery saver',
        subtitle: 'Stops the rain and all motion',
        control: SwitchControl(isOn: false),
      ),
    ]);
  });
}

void _themeTests() {
  test('choosing a theme stores it alone, and the other rows keep their '
      'values', () async {
    final page = await _pageWith(
      settings: _defaults
          .withValue(Setting.rain, false)
          .withValue(Setting.reduceMotion, true)
          .withValue(Setting.batterySaver, true),
    );

    page.commands.choose(Setting.theme.key, 1);
    final write = page.settings.writes.single;
    expect((write.setting, write.value), (Setting.theme, AppThemeChoice.light));
    write.succeed();
    await page.container.pump();

    expect(page.chosenIndex(Setting.theme), 1);
    expect(page.isOn(Setting.rain), isFalse);
    expect(page.isOn(Setting.reduceMotion), isTrue);
    expect(page.isOn(Setting.batterySaver), isTrue);
  });
}

void _rainTests() {
  for (final (setting, reason) in const [
    (Setting.reduceMotion, _whileReduced),
    (Setting.batterySaver, _whileSaving),
  ]) {
    test('${setting.name} turns the rain off and says so, and its own value '
        'is there again after', () async {
      final page = await _pageWith();
      expect(page.allowsRain, isTrue);

      await page.turnOver(setting);
      expect(page.allowsRain, isFalse);
      expect(
        page.switchOf(Setting.rain),
        SwitchControl(isOn: false, lockedReason: reason),
      );
      expect(page.switchOf(setting).standsOut, isTrue);

      page.commands.toggle(Setting.rain.key);
      expect(page.settings.writes, hasLength(1));
      expect(page.stored.get(Setting.rain), isTrue);

      await page.turnOver(setting);
      expect(page.allowsRain, isTrue);
      expect(page.switchOf(Setting.rain), const SwitchControl(isOn: true));
      expect(page.switchOf(setting).standsOut, isFalse);
    });
  }

  test('with both on, the rain stays off until the second is off too, and '
      'names the one that is left', () async {
    final page = await _pageWith(
      settings: _defaults
          .withValue(Setting.reduceMotion, true)
          .withValue(Setting.batterySaver, true),
    );
    expect(page.switchOf(Setting.rain).lockedReason, _whileReduced);

    await page.turnOver(Setting.reduceMotion);
    expect(page.switchOf(Setting.rain).lockedReason, _whileSaving);
    expect(page.allowsRain, isFalse);
  });
}

void _systemTests() {
  for (final wasOn in const [false, true]) {
    test("the system's setting forces reduce motion on and says so, and then "
        'the row is ${wasOn ? 'on' : 'off'} as it was saved', () async {
      final page = await _pageWith(
        settings: _defaults.withValue(Setting.reduceMotion, wasOn),
      );

      await page.systemReducesMotion(isOn: true);
      final forced = page.switchOf(Setting.reduceMotion);
      expect((forced.isOn, forced.lockedReason), (true, _bySystem));
      expect(forced.standsOut, isTrue);
      expect(page.allowsRain, isFalse);
      expect(page.isOn(Setting.rain), isFalse);

      page.commands.toggle(Setting.reduceMotion.key);
      expect(page.settings.writes, isEmpty);
      expect(page.stored.get(Setting.reduceMotion), wasOn);

      await page.systemReducesMotion(isOn: false);
      final own = page.switchOf(Setting.reduceMotion);
      expect((own.isOn, own.lockedReason), (wasOn, null));
      expect(page.allowsRain, !wasOn);
    });
  }

  test('a change that was being stored when the system took over holds once '
      'the system lets go', () async {
    final page = await _pageWith(
      settings: _defaults.withValue(Setting.reduceMotion, true),
    );

    page.commands.toggle(Setting.reduceMotion.key);
    await page.systemReducesMotion(isOn: true);
    expect(page.isOn(Setting.reduceMotion), isTrue);
    page.settings.writes.single.succeed();
    await page.container.pump();
    expect(page.isOn(Setting.reduceMotion), isTrue);

    await page.systemReducesMotion(isOn: false);
    expect(page.isOn(Setting.reduceMotion), isFalse);
  });

  test(
    'what the system forces is shown before the settings are read',
    () async {
      final loaded = Completer<AppSettings>();
      final page = SettingsHarness(
        ownAppearance: true,
        settings: loaded.future,
      );
      expect(page.isOn(Setting.reduceMotion), isNull);

      await page.systemReducesMotion(isOn: true);
      expect(page.switchOf(Setting.reduceMotion).lockedReason, _bySystem);
      expect(page.isOn(Setting.reduceMotion), isTrue);
      expect(page.isOn(Setting.batterySaver), isNull);
    },
  );
}

void _manyChangesTest() {
  test('after any run of changes the rain row shows whether it rains, and says '
      'why where that is not what is stored', () async {
    final page = await _pageWith();
    final random = Random(11);
    var systemReduces = false;
    var differed = 0;

    for (var step = 0; step < 200; step++) {
      final setting = const [
        Setting.rain,
        Setting.reduceMotion,
        Setting.batterySaver,
        null,
      ][random.nextInt(4)];
      if (setting == null) {
        systemReduces = !systemReduces;
        await page.systemReducesMotion(isOn: systemReduces);
      } else if (page.switchOf(setting).lockedReason == null) {
        await page.turnOver(setting);
      }

      final rain = page.switchOf(Setting.rain);
      expect(rain.isOn, page.allowsRain, reason: 'step $step');
      if (rain.isOn != page.stored.get(Setting.rain)) {
        differed++;
        expect(rain.lockedReason, isNotNull, reason: 'step $step');
      }
    }
    expect(differed, greaterThan(20));
  });
}

void _searchTest() {
  test(
    'the longer words for motion and for the theme find their rows',
    () async {
      final page = await _pageWith();
      const moving = ['Reduce motion', 'Rain', 'Battery saver'];

      for (final (word, titles) in const [
        ('animations', moving),
        ('dark mode', ['Theme']),
        ('dark theme', ['Theme']),
        ('light mode', ['Theme']),
        ('light theme', ['Theme']),
      ]) {
        page.commands.search(word);

        expect(page.shownTitles, titles, reason: word);
      }
    },
  );
}
