import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import 'changed_downloads_samples.dart';
import 'downloads_page_stage.dart';

void main() {
  testWidgets(
    'the downloads page holds in each state, at every width and size of text',
    (tester) => smokePage<DownloadsState>(
      tester,
      page: const DownloadsPage(),
      states: _states,
      // The page never loads and never fails as a whole.
      statusOf: null,
      moreWidths: const [320, 1000],
      overridesFor: (state) => [
        ...downloadsFakes(state),
        coverArtCacheProvider.overrideWithValue(FakeCovers()),
        coverStyleProvider.overrideWithValue(CoverStyle.plain),
        offlineModeProvider.overrideWith(() => TestOffline(false)),
      ],
    ),
  );
}

final _states = {
  'empty': downloadsState(),
  'empty and offline': downloadsState(isOffline: true),
  'empty and waiting for the server': downloadsState(isWaitingForServer: true),
  'every list': approvedDownloads,
  'every list, offline': offlineDownloads,
  'every part': fullDownloads(),
  'every part, offline': fullDownloads(isOffline: true),
  'only changed': downloadsState(changed: approvedChanged),
  'only finished': downloadsState(finished: approvedFinished),
  'long names and a long sentence': downloadsState(
    active: [activeRow('a', longTitle, artist: longArtist, bytes: 123456789)],
    queued: [queuedRow('b', longTitle, codec: 'ALAC', bytes: 123456789)],
    finished: [
      savedRow(
        'c',
        longTitle,
        artist: longArtist,
        codec: 'ALAC',
        bytes: 123456789,
      ),
      failedRow(message: longSentence),
    ],
    damaged: [
      damagedRow(
        'e',
        longTitle,
        artist: longArtist,
        album: '$longTitle, Remastered',
      ),
    ],
    usage: const DownloadsUsage(
      trackCount: 123456,
      bytes: 1234567890123,
      quality: 'original',
    ),
    volumeBytes: 2000000000000,
  ),
};
