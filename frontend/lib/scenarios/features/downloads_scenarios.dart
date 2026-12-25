import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/downloads_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The Downloads page with its real view model over downloads in memory.
///
/// - `downloads`: the page as it opens with all three lists, shot 'Lists'. For
///   'Next track' a download ends and one that waited starts, for 'Album
///   cancelled' the album is cancelled, for 'Tried again' the failed one waits
///   again, and for 'Cleared' the finished ones go.
/// - `downloads_offline`: the same lists while the server cannot be reached.
/// - `downloads_empty`: without any download.
List<Scenario> downloadsScenarios() => const [
  Scenario(name: 'downloads', open: _run),
  Scenario(name: 'downloads_offline', open: _offline),
  Scenario(name: 'downloads_empty', open: _empty),
];

TrackUI _track(String title) =>
    sampleLibrary.tracks.firstWhere((track) => track.title == title);

final _orchardRain = _track('Orchard Rain');
final _openSignal = _track('Open Signal');
final _winterRoad = _track('Winter Road');
final _paperHearts = sampleLibrary.albums[1];

/// In the order in which they were queued.
Map<TrackUI, DownloadStatus> _jobs() => {
  _track('Soft Moon'): const Completed(sizeBytes: 5184000),
  _track('Second Sky'): const Completed(sizeBytes: 6984000),
  _winterRoad: const Failed(message: 'The connection was lost.'),
  _track('Hollow Season'): const Active(progress: 0.6),
  _orchardRain: const Active(progress: 0.9),
  _track('Still Shore'): const Active(progress: 0.25),
  for (final track in sampleLibrary.tracksOf(_paperHearts))
    if (!track.isDownloaded) track: const Queued(),
  _openSignal: const Queued(),
  _track('Late Moon'): const Queued(),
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
