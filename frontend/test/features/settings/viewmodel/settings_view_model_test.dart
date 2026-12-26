// What the rows of the Settings page show, and what the user's commands do.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/services/app_settings.dart';

import '../../../helpers/queued_toasts.dart';
import '../settings_harness.dart';

const _notSaved = ToastMessage("Couldn't save this setting.");

SettingsHarness _pageWith(
  List<SettingsRow> rows, {
  FutureOr<AppSettings> settings = const AppSettings(),
}) => SettingsHarness(
  rows: {SettingsSection.appearance: rows},
  settings: settings,
);

String _themeLabel(AppThemeChoice theme) => switch (theme) {
  AppThemeChoice.dark => 'Night',
  AppThemeChoice.light => 'Day',
};

/// Light first: another order than that of the enum.
ChoiceRow<AppThemeChoice> _themeRow({String? lockedReason}) => ChoiceRow(
  Setting.theme,
  title: 'Theme',
  lockedReason: lockedReason,
  values: const [AppThemeChoice.light, AppThemeChoice.dark],
  labelOf: _themeLabel,
);

const _rain = SwitchRow(Setting.rain, title: 'Rain');
const _saver = SwitchRow(Setting.batterySaver, title: 'Battery saver');

void main() {
  _shownTests();
  _compactSubtitleTests();
  _unreadSettingsTests();
  _changeTests();
  _refusedTests();
  _pressTests();
  _linkOfAValueTests();
  _manyChangesTest();
  _serverRowsTests();
}

void _shownTests() {
  test('each kind of row gives the view plain values', () async {
    final page = _pageWith([
      const SwitchRow(
        Setting.rain,
        title: 'Rain',
        subtitle: 'Behind the page',
        lockedReason: 'Off to save the battery',
      ),
      _themeRow(),
      const LinkRow(
        id: 'more',
        title: 'More',
        destination: OpenSyncDiagnostics(),
      ),
      const LinkRow(
        id: 'sync',
        title: 'History sync',
        label: 'Details',
        destination: OpenSyncDiagnostics(),
      ),
      ActionRow(
        id: 'quality',
        title: 'Quality',
        value: '192 kbps',
        isRunning: true,
        onPressed: () {},
      ),
      const ValueRow(
        id: 'room',
        title: 'On this device',
        value: '8 GB of 32 GB',
        share: 0.25,
      ),
      const ValueRow(id: 'server', title: 'Server', value: null),
    ], settings: const AppSettings().withValue(Setting.rain, false));
    await page.load();

    expect(page.shownRows, [
      const SettingsRowState(
        id: 'settings.rain',
        title: 'Rain',
        subtitle: 'Behind the page',
        control: SwitchControl(
          isOn: false,
          lockedReason: 'Off to save the battery',
        ),
      ),
      SettingsRowState(
        id: 'settings.theme',
        title: 'Theme',
        control: ChoiceControl(labels: ['Day', 'Night'], chosenIndex: 1),
      ),
      const SettingsRowState(id: 'more', title: 'More', control: LinkControl()),
      const SettingsRowState(
        id: 'sync',
        title: 'History sync',
        control: LinkControl(label: 'Details'),
      ),
      const SettingsRowState(
        id: 'quality',
        title: 'Quality',
        control: ActionControl(value: '192 kbps', isRunning: true),
      ),
      const SettingsRowState(
        id: 'room',
        title: 'On this device',
        control: ValueControl(value: '8 GB of 32 GB', share: 0.25),
      ),
      const SettingsRowState(
        id: 'server',
        title: 'Server',
        control: ValueControl(value: null),
      ),
    ]);
  });

  test(
    'a stored value that a choice does not offer leaves none chosen',
    () async {
      final page = _pageWith([
        ChoiceRow(
          Setting.coverStyle,
          title: 'Cover style',
          values: const [CoverStyle.plain],
          labelOf: (style) => style.name,
        ),
      ]);
      await page.load();

      expect(page.chosenIndex(Setting.coverStyle), isNull);
    },
  );
}

void _compactSubtitleTests() {
  test('each kind of row hands on its shorter subtitle', () {
    const long = 'Longer words';
    const short = 'Words';
    final page = _pageWith([
      const SwitchRow(
        Setting.rain,
        title: 'Rain',
        subtitle: long,
        compactSubtitle: short,
      ),
      ChoiceRow(
        Setting.theme,
        title: 'Theme',
        subtitle: long,
        compactSubtitle: short,
        values: AppThemeChoice.values,
        labelOf: _themeLabel,
      ),
      const LinkRow(
        id: 'more',
        title: 'More',
        subtitle: long,
        compactSubtitle: short,
        destination: OpenSyncDiagnostics(),
      ),
      ActionRow(
        id: 'quality',
        title: 'Quality',
        subtitle: long,
        compactSubtitle: short,
        onPressed: () {},
      ),
      const ValueRow(
        id: 'server',
        title: 'Server',
        subtitle: long,
        compactSubtitle: short,
        value: null,
      ),
    ]);

    expect(page.shownRows, hasLength(5));
    for (final row in page.shownRows) {
      expect(
        (row.subtitle, row.compactSubtitle),
        (long, short),
        reason: row.title,
      );
    }
  });
}

void _unreadSettingsTests() {
  test('until the settings are read their values are unknown and cannot be '
      'changed', () async {
    final loaded = Completer<AppSettings>();
    final page = _pageWith([_rain, _themeRow()], settings: loaded.future);

    page.commands
      ..toggle('settings.rain')
      ..choose('settings.theme', 0);

    expect(page.isOn(Setting.rain), isNull);
    expect(page.chosenIndex(Setting.theme), isNull);
    expect(page.settings.writes, isEmpty);

    loaded.complete(const AppSettings());
    await page.load();
    expect(page.isOn(Setting.rain), isTrue);
    expect(page.chosenIndex(Setting.theme), 1);
  });

  test('settings that cannot be read lock their rows and say so', () async {
    final page = _pageWith([
      _rain,
      const ValueRow(id: 'server', title: 'Server', value: 'music.example'),
    ], settings: Future.error(StateError('unreadable')));
    await expectLater(page.load(), throwsStateError);

    expect(
      page.controlOf('settings.rain'),
      const SwitchControl(
        isOn: null,
        lockedReason: "This device's saved settings could not be read.",
      ),
    );
    expect(
      page.controlOf('server'),
      const ValueControl(value: 'music.example'),
    );
  });
}

void _changeTests() {
  test('a switch stores its other value once, however often it is pressed '
      'meanwhile', () async {
    final page = _pageWith([_rain]);
    await page.load();

    page.commands
      ..toggle('settings.rain')
      ..toggle('settings.rain');

    final write = page.settings.writes.single;
    expect((write.setting, write.value), (Setting.rain, false));
    expect(page.isOn(Setting.rain), isFalse);

    write.succeed();
    await page.container.pump();
    expect(page.isOn(Setting.rain), isFalse);
    expect(queuedToasts(page.container), isEmpty);

    page.commands.toggle('settings.rain');
    expect(page.settings.writes.last.value, isTrue);
    expect(page.settings.writes, hasLength(2));
  });

  test('a choice stores the value under the label, once', () async {
    final page = _pageWith([_themeRow()]);
    await page.load();

    page.commands
      ..choose('settings.theme', 0)
      ..choose('settings.theme', 1);

    final write = page.settings.writes.single;
    expect((write.setting, write.value), (Setting.theme, AppThemeChoice.light));
    expect(page.chosenIndex(Setting.theme), 0);
  });

  test('a setting can be changed while another is being stored', () async {
    final page = _pageWith([_rain, _saver]);
    await page.load();

    page.commands
      ..toggle('settings.rain')
      ..toggle('settings.batterySaver');

    expect(
      [for (final write in page.settings.writes) (write.setting, write.value)],
      [(Setting.rain, false), (Setting.batterySaver, true)],
    );
  });

  test('a row that is locked, or not on the page, stores nothing', () async {
    final page = _pageWith([
      const SwitchRow(Setting.rain, title: 'Rain', lockedReason: 'Off'),
      _themeRow(lockedReason: 'Fixed'),
    ]);
    await page.load();

    page.commands
      ..toggle('settings.rain')
      ..choose('settings.theme', 0)
      ..toggle('settings.batterySaver');

    expect(page.settings.writes, isEmpty);
    expect(page.isOn(Setting.rain), isTrue);
  });
}

void _refusedTests() {
  test('a refused change is told, and the row shows the stored value and can '
      'be pressed again', () async {
    final page = _pageWith([_rain]);
    await page.load();
    page.commands.toggle('settings.rain');

    page.settings.writes.single.refuse();
    await page.container.pump();

    expect(page.isOn(Setting.rain), isTrue);
    expect(queuedToasts(page.container), [_notSaved]);
    expect(page.failures.lines, ["Couldn't save this setting. StateError"]);

    page.commands.toggle('settings.rain');
    expect(page.settings.writes, hasLength(2));
  });

  test('a change refused after the page was closed is still told', () async {
    final page = _pageWith([_rain]);
    await page.load();
    page.commands.toggle('settings.rain');

    page.view.close();
    await page.container.pump();
    page.settings.writes.single.refuse();
    await page.container.pump();

    expect(queuedToasts(page.container), [_notSaved]);
  });
}

void _pressTests() {
  test('a link opens its destination, and only a link or an action is '
      'pressed', () async {
    final page = _pageWith([
      const LinkRow(
        id: 'more',
        title: 'More',
        destination: OpenSyncDiagnostics(),
      ),
      const ValueRow(id: 'server', title: 'Server', value: 'music.example'),
      _rain,
    ]);
    await page.load();

    for (final row in ['more', 'server', 'settings.rain', 'unknown']) {
      page.commands.press(row);
    }

    expect(
      [
        for (final queued in page.container.read(effectsQueueProvider))
          queued.effect,
      ],
      [const DestinationEffect(OpenSyncDiagnostics())],
    );
    expect(page.settings.writes, isEmpty);
  });

  test('an action runs at each press, but not while it is running', () {
    late final SettingsHarness page;
    var runs = 0;
    Map<SettingsSection, List<SettingsRow>> rows({required bool isRunning}) => {
      SettingsSection.syncAndStorage: [
        ActionRow(
          id: 'sync',
          title: 'Sync now',
          isRunning: isRunning,
          onPressed: () {
            runs++;
            page.rows = rows(isRunning: true);
          },
        ),
      ],
    };
    page = SettingsHarness(rows: rows(isRunning: false));

    page.commands
      ..press('sync')
      ..press('sync');
    expect(runs, 1);

    page.rows = rows(isRunning: false);
    page.commands.press('sync');
    expect(runs, 2);
  });
}

void _manyChangesTest() {
  test('after any run of presses, saves and refusals a row shows what is being '
      'stored, else what is stored', () async {
    const settings = [Setting.rain, Setting.batterySaver];
    final page = _pageWith([_rain, _saver]);
    await page.load();
    final random = Random(7);
    final stored = {Setting.rain: true, Setting.batterySaver: false};
    final out = <Setting<bool>, SettingWrite>{};
    var refused = 0;

    for (var step = 0; step < 200; step++) {
      final setting = settings[random.nextInt(2)];
      switch (random.nextInt(3)) {
        case 0:
          page.commands.toggle(setting.key);
          out.putIfAbsent(setting, () => page.settings.writes.last);
        case 1:
          final write = out.remove(setting)?..succeed();
          if (write != null) stored[setting] = !stored[setting]!;
        case 2:
          final write = out.remove(setting)?..refuse();
          if (write != null) refused++;
      }
      await page.container.pump();

      for (final setting in settings) {
        final isBeingStored = out.containsKey(setting);
        expect(
          page.isOn(setting),
          isBeingStored ? !stored[setting]! : stored[setting],
          reason: 'step $step, ${setting.name}',
        );
      }
    }
    expect(queuedToasts(page.container), hasLength(refused));
    expect(refused, greaterThan(10));
  });
}

void _linkOfAValueTests() {
  const room = ValueRow(
    id: 'room',
    title: 'On this device',
    value: '8 GB',
    link: LinkRow(
      id: 'manage',
      title: 'Manage downloads',
      keywords: ['delete'],
      destination: OpenDownloads(),
    ),
  );

  test('the link of a value is shown with it and followed by its own id', () {
    final page = _pageWith([room]);
    expect(
      page.controlOf('room'),
      const ValueControl(
        value: '8 GB',
        link: SettingsRowState(
          id: 'manage',
          title: 'Manage downloads',
          control: LinkControl(),
        ),
      ),
    );

    page.commands
      ..press('room')
      ..press('manage');
    expect(
      [
        for (final queued in page.container.read(effectsQueueProvider))
          queued.effect,
      ],
      const [DestinationEffect(OpenDownloads())],
    );
  });

  test('a search finds a value by the title and the keywords of its link', () {
    final page = _pageWith([room]);
    for (final (text, found) in const [
      ('manage', ['On this device']),
      ('delete', ['On this device']),
      ('room', <String>[]),
    ]) {
      page.commands.search(text);
      expect(page.shownTitles, found, reason: text);
    }
  });
}

void _serverRowsTests() {
  test('the rows of Server & account stay as they are while a search finds '
      'none of them, and follow their feature', () {
    ActionRow signOut({bool isRunning = false}) => ActionRow(
      id: 'signOut',
      title: 'Sign out',
      isRunning: isRunning,
      onPressed: () {},
    );
    List<SettingsRowState> shown({required bool isRunning}) => [
      SettingsRowState(
        id: 'signOut',
        title: 'Sign out',
        control: ActionControl(isRunning: isRunning),
      ),
    ];
    final page = SettingsHarness(
      rows: {
        SettingsSection.appearance: const [_rain],
        SettingsSection.serverAndAccount: [signOut()],
      },
    );
    expect(page.state.serverRows, shown(isRunning: false));

    page.commands.search('echo');
    expect(page.state.sections, isEmpty);
    expect(page.state.serverRows, shown(isRunning: false));

    page.rows = {
      SettingsSection.serverAndAccount: [signOut(isRunning: true)],
    };
    expect(page.state.serverRows, shown(isRunning: true));

    page.rows = const {
      SettingsSection.appearance: [_rain],
    };
    expect(page.state.serverRows, isEmpty);
  });
}
