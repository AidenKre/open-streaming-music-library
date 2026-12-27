import 'dart:async';

import 'package:frontend/features/player/viewmodel/preview_commands.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:riverpod/riverpod.dart';

/// The preview, which ends once no page that shows it is drawn any more.
class PreviewViewModel extends ViewModel<PreviewState>
    implements PreviewCommands {
  late PreviewPlayer _player;

  /// Whether a preview was started here and not closed since. Only that one is
  /// ended with the last page.
  bool _isOpen = false;

  @override
  PreviewState build() {
    _player = ref.read(previewPlayerProvider.notifier);
    // Watching the player would build this again, and dispose it, at every
    // change.
    ref
      ..listen(previewPlayerProvider, (_, preview) => state = preview)
      ..onCancel(() => unawaited(_closeUnlessShown()))
      ..onDispose(_closeIfOpen);
    return ref.read(previewPlayerProvider);
  }

  /// A provider that watches this one stops listening when it is to build again
  /// and listens anew when it has, so only then is it known that no page is
  /// left.
  Future<void> _closeUnlessShown() async {
    final ref = this.ref;
    // The new build is asked for right after the listener stopped.
    await Future<void>.microtask(() {});
    await ref.container.pump();
    if (ref.mounted && ref.isPaused) _closeIfOpen();
  }

  void _closeIfOpen() {
    if (_isOpen) close();
  }

  void _play(PreviewSource source) {
    _isOpen = true;
    unawaited(_player.play(source));
    if (ref.isPaused) unawaited(_closeUnlessShown());
  }

  @override
  void playStaged(String itemUuid) => _play(StagedUploadPreview(itemUuid));

  @override
  void playLibraryTrack(String trackUuid) =>
      _play(LibraryTrackPreview(trackUuid));

  @override
  void pause() => unawaited(_player.pause());

  @override
  void resume() => unawaited(_player.resume());

  @override
  void seek(Duration position) => unawaited(_player.seek(position));

  @override
  void close() {
    _isOpen = false;
    unawaited(_player.close());
  }

  @override
  void closeOwn(bool Function(PreviewSource source) isOwn) {
    // This one's own state stands still while no page is drawn.
    final source = ref.read(previewPlayerProvider).source;
    if (source != null && isOwn(source)) close();
  }
}

final previewStateProvider =
    NotifierProvider.autoDispose<PreviewViewModel, PreviewState>(
      PreviewViewModel.new,
    );

final previewCommandsProvider = Provider.autoDispose<PreviewCommands>(
  (ref) => ref.watch(previewStateProvider.notifier),
);
