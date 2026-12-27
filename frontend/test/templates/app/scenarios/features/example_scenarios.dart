import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/press.dart';
import 'package:frontend/scenarios/scenario.dart';

import '../../features/example/example.dart';

/// `example_retry`: the page of an album of the sample library with its real
/// view model. The first read of the album fails, and a press on 'Try again'
/// reads it.
List<Scenario> exampleScenarios() => const [
  Scenario(name: 'example_retry', open: _retry),
];

ScenarioScreen _retry() {
  final album = sampleLibrary.albums.first;
  final tracks = sampleLibrary.tracksOf(album);
  final summary = AlbumSummary(
    album: album,
    trackCount: tracks.length,
    duration: tracks.fold<double>(0, (sum, track) => sum + track.duration!),
    codec: tracks.first.codec,
    sampleRateHz: tracks.first.sampleRateHz,
    downloadedCount: tracks.where((track) => track.isDownloaded).length,
    downloadedBytes: null,
    downloadedQuality: null,
  );
  var reads = 0;
  return ScenarioScreen(
    home: ExamplePage(
      album: AlbumScope(artistId: album.artistId, albumId: album.id),
    ),
    overrides: [
      // Riverpod reads again by itself after an Exception, not after an Error.
      albumSummaryProvider.overrideWith(
        (ref, _) => ++reads == 1
            ? Stream.error(StateError('The first read fails'))
            : Stream.value(summary),
      ),
    ],
    steps: [
      const ScenarioStep(label: 'Could not be read', action: 'open'),
      ScenarioStep(
        label: 'Read',
        action: 'try again',
        run: () async => pressButton(ExamplePage.retryKey),
      ),
    ],
  );
}
