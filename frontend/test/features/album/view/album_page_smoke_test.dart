import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../player/view/player_stage.dart' show longTitle;
import 'album_page_stage.dart';

void main() {
  testWidgets(
    'the album page holds in each state, at every width and size of text',
    (tester) => smokePage<AlbumState>(
      tester,
      page: const AlbumPage(album: shownAlbum),
      states: _states,
      statusOf: (state) => state.status,
      moreWidths: const [320, 600, 800, 1000],
      overridesFor: (state) => [
        ...albumFakes(state),
        coverArtCacheProvider.overrideWithValue(FakeCovers()),
        coverStyleProvider.overrideWithValue(CoverStyle.plain),
        offlineModeProvider.overrideWith(() => TestOffline(false)),
      ],
    ),
  );
}

final _states = {
  'loading': loadingAlbum,
  'gone': goneAlbum,
  'failed': failedAlbum,
  'ready': albumState(),
  'every kind of row, while the library syncs and more is read': albumState(
    syncLine: const SyncingLine(),
    moreStatus: const LoadingStatus(),
    rows: [
      albumRow('a', title: 'Without a number and a length'),
      albumRow(
        'b',
        number: 2,
        title: 'Waits',
        download: const DownloadWaiting(),
      ),
      albumRow(
        'c',
        number: 3,
        title: 'Runs and is converted',
        download: const DownloadRunning(progress: 0.45),
        isConverting: true,
      ),
      albumRow(
        'd',
        number: 4,
        title: 'Damaged',
        download: const DownloadDamaged(),
        isPlaying: true,
      ),
      albumRow('e', number: 105, title: 'Cannot play', canPlay: false),
      albumRow(
        'f',
        number: 6,
        title: 'Of a codec that cannot play',
        unsupportedCodec: 'ALAC',
      ),
    ],
  ),
  'little known, after two failed reads': albumState(
    header: barelyKnown,
    syncLine: const SyncFailedLine(),
    moreStatus: const ErrorStatus(
      message: albumRowsFailedMessage,
      canRetry: true,
    ),
  ),
  'long names, and a sync that is refused': albumState(
    syncLine: const SyncRefusedLine('Ask the owner.'),
    header: longNames,
    rows: [albumRow('a', number: 1, title: longTitle, isPlaying: true)],
  ),
  'nothing offered, and a restored server': albumState(
    syncLine: const ServerRestoredLine(),
    canPlay: false,
    playOffReason: 'Nothing here plays offline.',
    offersDownload: false,
    canRefresh: false,
    rows: [
      for (final row in songs(3))
        albumRow(
          row.id,
          number: row.number,
          title: row.title,
          offersDownload: false,
          canPlay: false,
        ),
    ],
  ),
  'busy': albumState(isBusy: true),
  'nothing on the device': unsavedAlbum(),
  'all on the device': albumState(
    header: withSaved(11, bytes: 60000000, quality: '192 kbps'),
    offersDownload: false,
  ),
  'a part of an unknown size on the device': albumState(header: withSaved(4)),
  'offline, with a part on the device': albumState(
    offersDownload: false,
    canRefresh: false,
  ),
  'selecting, with nothing selected': selectingAlbum({}),
  'selecting, with long names': albumState(
    header: longNames,
    rows: [
      albumRow('a', number: 1, title: longTitle, isSelected: true),
      albumRow('b', number: 2, title: 'Cannot play', canPlay: false),
    ],
    isSelecting: true,
  ),
};
