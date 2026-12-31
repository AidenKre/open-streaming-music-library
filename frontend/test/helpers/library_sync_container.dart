import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';

import 'stub_track_sync.dart';
import 'test_container.dart';
import 'test_offline.dart';

/// A container whose library sync has already answered [initial], with the
/// sync and the offline flag for the test to steer.
Future<(ProviderContainer, RecordingTrackSync, TestOffline)>
librarySyncContainer(TrackSyncState initial, {bool offline = false}) async {
  final sync = RecordingTrackSync(initial: initial);
  final offlineMode = TestOffline(offline);
  final container = testContainer(
    overrides: [
      trackSyncProvider.overrideWith(() => sync),
      offlineModeProvider.overrideWith(() => offlineMode),
    ],
  );
  await container.read(trackSyncProvider.future);
  return (container, sync, offlineMode);
}
