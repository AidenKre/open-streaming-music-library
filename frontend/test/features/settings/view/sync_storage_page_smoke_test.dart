import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/downloads_usage.dart';

import '../../../helpers/page_smoke.dart';
import '../../player/view/player_stage.dart' show longTitle;
import 'sync_storage_stage.dart';

void main() {
  testWidgets(
    'the page Sync & storage holds in each state, at every width and size of '
    'text',
    (tester) => smokePage<SyncStorageState>(
      tester,
      page: const SyncStoragePage(),
      states: _states,
      // The page never loads and never fails as a whole.
      statusOf: null,
      moreWidths: const [320, 1000],
      overridesFor: syncStorageFakes,
    ),
  );
}

final _states = {
  'nothing known': SyncStorageState(
    parts: [for (final part in SyncPart.values) SyncPartState(part)],
  ),
  'as approved': syncStorageState(),
  'all open': syncStorageState(parts: fineParts(open: {...SyncPart.values})),
  'all open, each with a problem': syncStorageState(
    parts: troubledParts(open: {...SyncPart.values}),
  ),
  'no downloads': syncStorageState(
    recentSyncs: [],
    usage: const DownloadsUsage(trackCount: 0, bytes: 0, quality: null),
    albums: () => null,
  ),
  'long names': syncStorageState(
    serverName: 'music-of-the-whole-family.and-friends.home.example.net:8443',
    usage: const DownloadsUsage(
      trackCount: 123456,
      bytes: 1234567890123,
      quality: 'original',
    ),
    volumeBytes: 2000000000000,
    albums: () => LargestAlbums([
      LabelledFacts(longTitle, const ['1,234 tracks', '123 GB']),
    ], moreCount: 12345),
  ),
};
