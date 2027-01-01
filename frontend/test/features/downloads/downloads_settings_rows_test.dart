import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/services/device_storage.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/shell/settings_rows.dart';

import '../settings/settings_harness.dart';
import 'downloads_harness.dart';

void main() {
  // The Settings page asks the platform what may move.
  TestWidgetsFlutterBinding.ensureInitialized();

  _rowTests();
  _linkTests();
  _qualityTests();
}

typedef _Shown = ({String? value, double? share, String? tracks, String? link});

const _manage = 'Manage downloads';

/// What the Downloads section of the Settings page shows, by the title of the
/// row.
Map<String, _Shown> _rowsOf(SettingsState state) => {
  for (final section in state.sections)
    if (section.section == SettingsSection.downloads)
      for (final SettingsRowState(:title, :subtitle, :control) in section.rows)
        title: switch (control) {
          ValueControl(:final value, :final share, :final link) => (
            value: value,
            share: share,
            tracks: subtitle,
            link: link?.title,
          ),
          ActionControl(:final value) => (
            value: value,
            share: null,
            tracks: subtitle,
            link: null,
          ),
          _ => (value: null, share: null, tracks: subtitle, link: null),
        },
};

const _Shown _quality = (
  value: '192 kbps',
  share: null,
  tracks: 'for new downloads only',
  link: null,
);

const _onlyTheLink = {
  'Download quality': _quality,
  _manage: (value: null, share: null, tracks: null, link: null),
};

void _rowTests() {
  test('the Settings page follows the room and the number of the downloads, '
      'and has only the link without one', () async {
    final h = await DownloadsHarness.create();
    h.volumeBytes = 32000000000;
    Future<Map<String, _Shown>> shows(
      bool Function(Map<String, _Shown>) test,
    ) => h
        .firstState(
          settingsStateProvider,
          (state) => test(_rowsOf(state)),
          describe: (state) => state == null ? '' : '${_rowsOf(state)}',
        )
        .then(_rowsOf);
    bool says(Map<String, _Shown> rows, String tracks) =>
        rows['On this device']?.tracks == tracks;

    await h.open();
    expect(await shows((rows) => rows.isNotEmpty), _onlyTheLink);

    await h.keep('t2', quality: '192', bytes: 8000000);
    expect(
      await shows((rows) => says(rows, '1 track downloaded at 192 kbps')),
      {
        'Download quality': _quality,
        'On this device': (
          value: '8.0 MB of 32 GB',
          share: 0.00025,
          tracks: '1 track downloaded at 192 kbps',
          link: _manage,
        ),
      },
    );

    await h.keep('t1', quality: '192', bytes: 312000000);
    expect(
      await shows((rows) => says(rows, '2 tracks downloaded at 192 kbps')),
      {
        'Download quality': _quality,
        'On this device': (
          value: '320 MB of 32 GB',
          share: 0.01,
          tracks: '2 tracks downloaded at 192 kbps',
          link: _manage,
        ),
      },
    );

    await h.removeDownload('t1');
    final afterOne = await shows(
      (rows) => says(rows, '1 track downloaded at 192 kbps'),
    );
    expect(afterOne['On this device']?.value, '8.0 MB of 32 GB');

    await h.removeDownload('t2');
    expect(await shows((rows) => rows.containsKey(_manage)), _onlyTheLink);
  });

  test('the Settings page leaves out a room and a total that are not '
      'known', () async {
    final h = await DownloadsHarness.create();
    await h.keep('t2', quality: '192', bytes: 8000000);
    await h.open();
    _Shown? row() =>
        _rowsOf(h.container.read(settingsStateProvider))['On this device'];
    h.container.listen(settingsStateProvider, (_, _) {});
    expect((row()?.value, row()?.share), ('8.0 MB', null));

    h.volumeBytes = 32000000000;
    await h.keep('t1', quality: '192');
    await h.shows((state) => state.usage?.trackCount == 2);
    await h.container.pump();
    expect((row()?.value, row()?.share), (null, null));
    expect(row()?.tracks, '2 tracks downloaded at 192 kbps');
  });
}

void _linkTests() {
  test('Manage downloads opens the Downloads page, with and without a '
      'download', () async {
    final h = await DownloadsHarness.create();
    h.container.listen(settingsStateProvider, (_, _) {});
    await h.open();
    SettingsRowState row() => h.container
        .read(settingsStateProvider)
        .sections
        .singleWhere((s) => s.section == SettingsSection.downloads)
        .rows
        .last;
    final commands = h.container.read(settingsCommandsProvider);

    commands.press(row().id);
    expect(h.destinations, const [OpenDownloads()]);

    await h.keep('t2');
    await h.shows((state) => state.usage?.trackCount == 1);
    await h.container.pump();
    commands
      ..press(row().id)
      ..press((row().control as ValueControl).link!.id);
    expect(h.destinations, const [OpenDownloads(), OpenDownloads()]);
  });
}

/// The Settings page with the rows of the app, over what the read of the
/// settings gives.
SettingsHarness _pageOver(Future<AppSettings> settings) => SettingsHarness(
  settings: settings,
  overrides: [
    activitySourcesProvider.overrideWithValue(const []),
    downloadedStatsProvider.overrideWith((_) => const Stream.empty()),
    downloadsVolumeBytesProvider.overrideWith((_) => null),
  ],
  contributed: settingsRowsOverride,
);

void _qualityTests() {
  test('the quality stands first in the section, follows the setting, and its '
      'button asks for another default', () async {
    final h = await DownloadsHarness.create();
    h.container.listen(settingsStateProvider, (_, _) {});
    await h.open();
    SettingsRowState row() => h.container
        .read(settingsStateProvider)
        .sections
        .singleWhere((s) => s.section == SettingsSection.downloads)
        .rows
        .first;
    expect(row().title, 'Download quality');
    expect(row().compactSubtitle, 'new downloads only');
    expect(row().control, const ActionControl(value: '192 kbps'));

    h.container.read(settingsCommandsProvider).press(row().id);
    final asked = h.container.read(downloadQualityPromptProvider);
    expect(asked?.purpose, const SetDefaultQuality());

    h.downloadQuality = 'original';
    await h.container.pump();
    expect(row().control, const ActionControl(value: 'Original'));
  });

  test('while the settings are read the row names no quality and asks '
      'nothing yet', () async {
    final read = Completer<AppSettings>();
    final page = _pageOver(read.future);
    ActionControl control() => page.shownRows.first.control as ActionControl;
    void press() => page.commands.press(page.shownRows.first.id);
    expect(control(), const ActionControl(label: 'Change'));
    press();
    expect(page.container.read(downloadQualityPromptProvider), isNull);

    read.complete(const AppSettings());
    await page.load();
    await page.container.pump();
    expect(control(), const ActionControl(value: 'Original'));
    press();
    expect(page.container.read(downloadQualityPromptProvider), isNotNull);
  });

  test('while the settings cannot be read the row says so and asks '
      'nothing', () async {
    final page = _pageOver(Future.error(StateError('unreadable')));
    await expectLater(page.load(), throwsStateError);
    await page.container.pump();
    final row = page.shownRows.first;
    expect(
      row.control,
      const ActionControl(
        label: 'Change',
        lockedReason: "This device's saved settings could not be read.",
      ),
    );
    page.commands.press(row.id);
    expect(page.container.read(downloadQualityPromptProvider), isNull);
  });
}
