import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/library_sync_status.dart';

import '../../helpers/library_harness.dart' show conversionOf;
import '../../helpers/short_timers.dart';
import 'album_harness.dart';

void main() {
  _changeTests();
}

void _changeTests() {
  test(
    'an open page that is not drawn keeps its selection through every change '
    'of what it shows, also of what another page draws, and shows it later',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create();
      h.container.read(navigationCommandsProvider).open(const OpenAlbum(air));
      await h.open();
      h.commands()
        ..pressSelect()
        ..tapRow('e');
      h.leave();
      // What the rest of the app draws meanwhile.
      h.container
        ..listen(currentTrackProvider, (_, _) {})
        ..listen(syncLineProvider, (_, _) {});
      await h.container.pump();

      final playing = (await h.track('h')).track;
      final changes = <Future<void> Function()>[
        () async => h.player.report(
          AudioState(playback: PlaybackSlice(currentTrack: playing)),
        ),
        () async => h.sync.set(const TrackSyncState(library: SyncingLine())),
        () async => h.putDownload('f', const Queued()),
        () async => h.conversions.put([conversionOf('g', jobId: 1)]),
        () => h.retitle('a', 'Night Drive'),
        () async => h.goOffline(),
      ];
      for (final (index, change) in changes.indexed) {
        await change();
        await pumpEventQueue();
        expect(
          h.container.exists(albumStateProvider(air)),
          isTrue,
          reason: 'after change $index',
        );
      }

      h.listen();
      final state = await h.shows(
        (state) => state.row('a').title == 'Night Drive',
      );
      expect(state.selected, ['e']);
      expect(state.row('h').isPlaying, isTrue);
      expect(state.row('f').download, const DownloadWaiting());
      expect(state.row('g').isConverting, isTrue);
      expect(state.canRefresh, isFalse);
    }),
  );
}
