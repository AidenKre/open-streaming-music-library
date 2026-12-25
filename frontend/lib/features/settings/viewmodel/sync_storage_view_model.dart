import 'package:frontend/features/settings/viewmodel/sync_storage_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// What the user can do on the page Sync & storage.
abstract interface class SyncStorageCommands {
  /// Shows the details of [part], or puts them away.
  void toggleDetails(SyncPart part);

  /// Has the sync of the listening history try again at once.
  void retryHistory();

  /// Asks whether the server's copy of the event of a conflict replaces the one
  /// of this device. Does nothing once the conflict is gone.
  void keepServerVersion(String eventUuid);

  /// Opens the library with only its downloads.
  void openDownloaded();
}

class SyncStorageViewModel extends ViewModel<SyncStorageState>
    implements SyncStorageCommands {
  @override
  SyncStorageState build() => throw UnimplementedError();

  @override
  void toggleDetails(SyncPart part) => throw UnimplementedError();

  @override
  void retryHistory() => throw UnimplementedError();

  @override
  void keepServerVersion(String eventUuid) => throw UnimplementedError();

  @override
  void openDownloaded() => throw UnimplementedError();
}

final syncStorageStateProvider =
    NotifierProvider.autoDispose<SyncStorageViewModel, SyncStorageState>(
      SyncStorageViewModel.new,
    );

final syncStorageCommandsProvider = Provider.autoDispose<SyncStorageCommands>(
  (ref) => ref.watch(syncStorageStateProvider.notifier),
);
