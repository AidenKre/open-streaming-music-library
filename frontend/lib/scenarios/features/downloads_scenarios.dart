import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/downloads_fakes.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/fakes/settings_fakes.dart';
import 'package:frontend/scenarios/press.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/shell/app_root.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/shell/settings_rows.dart';

/// The Downloads page with its real view model over downloads in memory.
///
/// - `downloads`: the page as it opens with all three lists, shot 'Lists'. For
///   'Next track' a download ends and one that waited starts, for 'Album
///   cancelled' the album is cancelled, for 'Tried again' the failed one waits
///   again, and for 'Cleared' the finished ones go.
/// - `downloads_offline`: the same lists while the server cannot be reached.
/// - `downloads_empty`: without any download.
/// - `downloads_changed`: with downloads that changed on the server and damaged
///   ones, and the room they all take. 'Review' is their sheet. Then one is
///   downloaded again, another one dismissed, and all of them.
/// - `downloads_changed_offline`: the same page and sheet offline.
/// - `downloads_in_settings`: the rows of the downloads on the Settings page,
///   as a download ends and as the last one is deleted, and for 'Managed' the
///   page that their link opens.
/// - `downloads_quality`: the row of the quality on the Settings page, the
///   question for another default, which is cancelled and then answered, and
///   the question for one album, which is then queued.
List<Scenario> downloadsScenarios() => const [
  Scenario(name: 'downloads', open: _run),
  Scenario(name: 'downloads_offline', open: _offline),
  Scenario(name: 'downloads_empty', open: _empty),
  Scenario(name: 'downloads_changed', open: _changed),
  Scenario(name: 'downloads_changed_offline', open: _changedOffline),
  Scenario(name: 'downloads_in_settings', open: _inSettings),
  Scenario(name: 'downloads_quality', open: _quality),
];

final _orchardRain = sampleLibrary.trackCalled('Orchard Rain');
final _openSignal = sampleLibrary.trackCalled('Open Signal');
final _winterRoad = sampleLibrary.trackCalled('Winter Road');
final _paperHearts = sampleLibrary.albumCalled('Paper Hearts');

/// In the order in which they were queued.
Map<TrackUI, DownloadStatus> _jobs() => {
  sampleLibrary.trackCalled('Soft Moon'): const Completed(sizeBytes: 5184000),
  sampleLibrary.trackCalled('Second Sky'): const Completed(sizeBytes: 6984000),
  _winterRoad: const Failed(message: 'The connection was lost.'),
  sampleLibrary.trackCalled('Hollow Season'): const Active(progress: 0.6),
  _orchardRain: const Active(progress: 0.9),
  sampleLibrary.trackCalled('Still Shore'): const Active(progress: 0.25),
  for (final track in sampleLibrary.tracksOf(_paperHearts))
    if (!track.isDownloaded) track: const Queued(),
  _openSignal: const Queued(),
  sampleLibrary.trackCalled('Late Moon'): const Queued(),
};

ScenarioScreen _screen(
  ScenarioDownloads downloads, {
  required String label,
  List<ScenarioStep> Function(DownloadsCommands Function() commands)? then,
}) {
  late WidgetRef ref;
  return ScenarioScreen(
    home: const DownloadsPage(),
    overrides: downloads.overrides,
    opener: (context, openerRef) {
      ref = openerRef;
      return SwitchOpener(context, ref);
    },
    steps: [
      ScenarioStep(label: label, action: 'open'),
      ...?then?.call(() => ref.read(downloadsCommandsProvider)),
    ],
  );
}

ScenarioScreen _run() {
  final downloads = ScenarioDownloads(jobs: _jobs());
  return _screen(
    downloads,
    label: 'Lists',
    then: (commands) => [
      ScenarioStep(
        label: 'Next track',
        action: 'end a download',
        run: () async => downloads
          ..finish(_orchardRain, bytes: 6288000)
          ..start(_openSignal),
      ),
      ScenarioStep(
        label: 'Album cancelled',
        action: 'cancel an album',
        run: () async => commands().pressCancelAlbum(_paperHearts.id),
      ),
      ScenarioStep(
        label: 'Tried again',
        action: 'try again',
        run: () async => commands().pressTryAgain(_winterRoad.uuidId),
      ),
      ScenarioStep(
        label: 'Cleared',
        action: 'clear',
        run: () async => commands().pressClear(),
      ),
    ],
  );
}

ScenarioScreen _offline() => _screen(
  ScenarioDownloads(isOffline: true, jobs: _jobs()),
  label: 'Offline',
);

ScenarioScreen _empty() => _screen(ScenarioDownloads(), label: 'Empty');

DownloadsUsage _usageOf(int trackCount, {required int megabytes}) =>
    DownloadsUsage(
      trackCount: trackCount,
      bytes: megabytes * 1000 * 1000,
      quality: '192',
    );

const _volumeBytes = 32 * 1000 * 1000 * 1000;

final _softMoon = sampleLibrary.trackCalled('Soft Moon');
final _secondSky = sampleLibrary.trackCalled('Second Sky');

ScenarioDownloads _withChanged({bool isOffline = false}) => ScenarioDownloads(
  isOffline: isOffline,
  changed: [_softMoon, _secondSky, sampleLibrary.trackCalled('Amber Garden')],
  damaged: [
    for (final title in const ['Slow Light', 'Low Bridge'])
      sampleLibrary.withDownload(
        sampleLibrary.trackCalled(title),
        isDownloaded: false,
        isDamaged: true,
      ),
  ],
  usage: _usageOf(70, megabytes: 352),
  volumeBytes: _volumeBytes,
);

final _review = ScenarioStep(
  label: 'Review',
  action: 'review the changed downloads',
  run: () async => pressButton(reviewChangedDownloadsKey),
);

ScenarioScreen _changed() => _screen(
  _withChanged(),
  label: 'Changed and damaged',
  then: (commands) => [
    _review,
    ScenarioStep(
      label: 'Downloading again',
      action: 're-download one',
      run: () async => commands().pressRedownloadChanged(_softMoon.uuidId),
    ),
    ScenarioStep(
      label: 'One dismissed',
      action: 'dismiss one',
      run: () async => commands().pressDismissChanged(_secondSky.uuidId),
    ),
    ScenarioStep(
      label: 'All dismissed',
      action: 'dismiss all',
      run: () async => commands().pressDismissAllChanged(),
    ),
  ],
);

ScenarioScreen _changedOffline() => _screen(
  _withChanged(isOffline: true),
  label: 'Offline, changed and damaged',
  then: (_) => [_review],
);

ScenarioScreen _inSettings() {
  final downloads = ScenarioDownloads(
    usage: _usageOf(69, megabytes: 347),
    volumeBytes: _volumeBytes,
  );
  late WidgetRef ref;
  ScenarioStep nowTaking(DownloadsUsage usage, String label, String action) =>
      ScenarioStep(
        label: label,
        action: action,
        run: () async => downloads.usage = usage,
      );
  return ScenarioScreen(
    home: openSettings(),
    overrides: [
      ...downloads.overrides,
      ...settingsOverrides(rows: settingsRowsOverride),
    ],
    opener: (context, openerRef) {
      ref = openerRef;
      return _PushOpener(context);
    },
    steps: [
      const ScenarioStep(label: 'Settings', action: 'open'),
      nowTaking(_usageOf(70, megabytes: 352), 'One more', 'end a download'),
      nowTaking(
        const DownloadsUsage(trackCount: 0, bytes: 0, quality: null),
        'None left',
        'delete the downloads',
      ),
      ScenarioStep(
        label: 'Managed',
        action: 'manage the downloads',
        run: () async =>
            ref.read(settingsCommandsProvider).press('downloads.manage'),
      ),
    ],
  );
}

ScenarioScreen _quality() {
  final downloads = ScenarioDownloads();
  final items = ScenarioItems();
  final scope = AlbumScope(
    artistId: _paperHearts.artistId,
    albumId: _paperHearts.id,
  );
  late WidgetRef ref;
  DownloadQualityCommands commands() =>
      ref.read(downloadQualityCommandsProvider);
  ScenarioStep askForDefault(String label) => ScenarioStep(
    label: label,
    action: 'press Change',
    run: () async => pressButton(settingsRowKey(Setting.downloadQuality.key)),
  );
  return ScenarioScreen(
    home: openSettings(),
    overrides: [
      ...downloads.overrides,
      ...settingsOverrides(rows: settingsRowsOverride),
      libraryActionsProvider.overrideWith((_) => ScenarioLibraryActions(items)),
    ],
    opener: (context, openerRef) {
      ref = openerRef;
      return SwitchOpener(context, ref);
    },
    steps: [
      const ScenarioStep(label: 'Settings', action: 'open'),
      askForDefault('Default asked'),
      ScenarioStep(
        label: 'Cancelled',
        action: 'cancel',
        run: () async => commands().cancelQuality(),
      ),
      ScenarioStep(
        label: 'Default changed',
        action: 'choose 320 kbps',
        run: () async {
          pressButton(settingsRowKey(Setting.downloadQuality.key));
          commands().chooseQuality('320');
          downloads.defaultQuality = '320';
        },
      ),
      ScenarioStep(
        label: 'One album asked',
        action: 'ask for one album',
        run: () async =>
            unawaited(commands().askQuality(DownloadInQuality(scope))),
      ),
      ScenarioStep(
        label: 'Album queued',
        action: 'choose 128 kbps',
        run: () async => commands().chooseQuality('128'),
      ),
    ],
  );
}

/// Puts a page on top of the one that is shown, as the runner has no tabs.
class _PushOpener implements DestinationOpener {
  const _PushOpener(this._context);

  final BuildContext _context;

  @override
  bool takesPlaceOfScreen(Destination destination) => true;

  @override
  void open(Destination destination) => unawaited(
    Navigator.of(_context).push<void>(
      MaterialPageRoute(
        builder: (context) => ColoredBox(
          color: context.osml.color(.background),
          child: pageToPush(context, destination),
        ),
      ),
    ),
  );
}
