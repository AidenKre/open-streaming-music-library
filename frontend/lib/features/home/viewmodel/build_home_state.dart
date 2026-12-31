import 'package:frontend/features/home/viewmodel/home_reading.dart';
import 'package:frontend/features/home/viewmodel/home_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:riverpod/riverpod.dart';

/// Home's state from what the model says ([reading]). [isShufflingLibrary] is
/// whether the shuffled library is being started.
HomeState buildHomeState(
  HomeReading reading, {
  required bool isDownloadedOnly,
  required bool isShufflingLibrary,
}) {
  final isSynced = reading.hasSynced ?? false;
  return HomeState(
    status: _status(reading, isDownloadedOnly: isDownloadedOnly),
    isDownloadedOnly: isDownloadedOnly,
    shuffleLibrary: reading.shuffle?.withBusy(isShufflingLibrary),
    trackCount: isSynced ? reading.tracks.value : null,
    albumCount: isSynced ? reading.albums.value : null,
    shortcuts: reading.shortcuts,
    syncLine: reading.syncLine,
    canRefresh: !reading.isOffline,
  );
}

LoadStatus _status(HomeReading reading, {required bool isDownloadedOnly}) {
  final HomeReading(:tracks, :downloads, :hasSynced, :isOffline) = reading;
  final count = tracks.value;
  if (count == null) {
    if (!tracks.hasError) return const LoadingStatus();
    return statusOfFailedLibrary(
      downloadedCount: downloads.value,
      offersFilter: true,
      canRetry: !isOffline,
    );
  }
  if (hasSynced == null) return const LoadingStatus();
  if (!hasSynced) {
    if (reading.syncLine is SyncingLine) return LoadingStatus(done: count);
    // The server cannot be reached, and what is here is not all of it.
    if (isOffline) {
      return statusOfFailedLibrary(
        downloadedCount: downloads.value,
        offersFilter: true,
        message: libraryNotSyncedMessage,
        canRetry: false,
      );
    }
    if (count == 0) {
      return const EmptyStatus(
        message: libraryNotSyncedMessage,
        actions: [PageAction.retrySync],
      );
    }
  }
  if (count == 0) {
    return const EmptyStatus(actions: [PageAction.uploadFiles]);
  }
  return isDownloadedOnly ? _downloadedStatus(downloads) : const ReadyStatus();
}

/// Of a library with music, of which only the downloads are shown.
LoadStatus _downloadedStatus(AsyncValue<int> downloads) {
  if (downloads.value == 0) {
    return EmptyStatus(
      message: emptyListMessage(null, downloadedOnly: true),
      actions: const [PageAction.browseServer],
    );
  }
  // A number that cannot be read hides nothing.
  return downloads.value != null || downloads.hasError
      ? const ReadyStatus()
      : const LoadingStatus();
}
