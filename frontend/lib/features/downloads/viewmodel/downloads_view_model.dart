import 'package:frontend/features/downloads/viewmodel/downloads_commands.dart';
import 'package:frontend/features/downloads/viewmodel/downloads_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// The Downloads page. All it shows is the model's, so it ends with its last
/// listener and nothing is lost.
class DownloadsViewModel extends ViewModel<DownloadsState>
    implements DownloadsCommands {
  @override
  DownloadsState build() => throw UnimplementedError();

  @override
  void pressDownloadMusic() => throw UnimplementedError();

  @override
  void pressCancel(String id) => throw UnimplementedError();

  @override
  void pressCancelAlbum(int albumId) => throw UnimplementedError();

  @override
  void pressTryAgain(String id) => throw UnimplementedError();

  @override
  void pressClear() => throw UnimplementedError();

  @override
  void pressRedownloadChanged(String id) => throw UnimplementedError();

  @override
  void pressRedownloadAllChanged() => throw UnimplementedError();

  @override
  void pressDismissChanged(String id) => throw UnimplementedError();

  @override
  void pressDismissAllChanged() => throw UnimplementedError();

  @override
  void pressRedownloadDamaged(String id) => throw UnimplementedError();

  @override
  void pressRedownloadAllDamaged() => throw UnimplementedError();

  @override
  void pressDeleteDamaged(String id) => throw UnimplementedError();
}

final downloadsStateProvider =
    NotifierProvider.autoDispose<DownloadsViewModel, DownloadsState>(
      DownloadsViewModel.new,
    );

final downloadsCommandsProvider = Provider.autoDispose<DownloadsCommands>(
  (ref) => ref.watch(downloadsStateProvider.notifier),
);
