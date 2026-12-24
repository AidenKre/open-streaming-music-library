import 'package:frontend/features/player/viewmodel/preview_commands.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:riverpod/riverpod.dart';

class PreviewViewModel extends ViewModel<PreviewState>
    implements PreviewCommands {
  @override
  PreviewState build() => const PreviewState();

  @override
  void playStaged(String itemUuid) => throw UnimplementedError();

  @override
  void playLibraryTrack(String trackUuid) => throw UnimplementedError();

  @override
  void pause() => throw UnimplementedError();

  @override
  void resume() => throw UnimplementedError();

  @override
  void seek(Duration position) => throw UnimplementedError();

  @override
  void close() => throw UnimplementedError();
}

final previewStateProvider =
    NotifierProvider.autoDispose<PreviewViewModel, PreviewState>(
      PreviewViewModel.new,
    );

final previewCommandsProvider = Provider.autoDispose<PreviewCommands>(
  (ref) => ref.watch(previewStateProvider.notifier),
);
