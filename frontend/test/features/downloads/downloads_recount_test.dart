import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download_providers.dart';

import '../../helpers/shown_states.dart';
import '../../repositories/catalog_seed.dart';
import 'downloads_harness.dart';

void main() {
  _recountTests();
}

int? _trackCount(DownloadsState state) =>
    (state.queued.single as QueuedAlbumRow).trackCount;

void _recountTests() {
  test(
    'the row of an album keeps how many tracks the album has while they are '
    'counted again after a sync, and a download does not count them',
    () async {
      final h = await DownloadsHarness.create();
      h.downloads.put([ofMoth('m2'), ofMoth('m1')]);
      expect(_trackCount(await h.open()), 5);
      final seen = <int?>[];
      h.container.listen(
        downloadsStateProvider,
        (_, state) => seen.add(_trackCount(state)),
      );

      await CatalogSeed(
        h.db,
      ).track('m6', artistId: 4, albumId: 9, albumName: 'Moth');
      await h.finishDownload('a1');
      // What a download does count again is read by now.
      await h.container.shows(
        albumDownloadCountsProvider(9),
        (read) => read.value?.total == 6,
        describe: (read) => '$read',
      );
      await h.container.pump();
      expect(_trackCount(h.state), 5);

      h.sync.set(const TrackSyncState(isSyncing: true));
      h.sync.set(const TrackSyncState());
      await h.shows((state) => _trackCount(state) == 6);
      expect(seen, everyElement(isNotNull));
    },
  );
}
