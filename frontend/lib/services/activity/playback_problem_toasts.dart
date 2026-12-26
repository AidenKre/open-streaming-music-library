import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/providers/providers.dart';
import 'package:riverpod/riverpod.dart';

/// While watched, tells the user of playback problems, a toast each. Files
/// found missing within [_missingFilesWindow] of the first share one toast.
final playbackProblemToastsProvider = Provider.autoDispose<void>((ref) {
  final toasts = _PlaybackProblemToasts(ref);
  final issues = ref
      .watch(playbackIssueBusProvider)
      .issues
      .listen(toasts.onIssue);
  ref.onDispose(() {
    unawaited(issues.cancel());
    toasts.dispose();
  });
});

const _missingFilesWindow = Duration(seconds: 1);

class _PlaybackProblemToasts {
  _PlaybackProblemToasts(this._ref);

  final Ref _ref;

  /// The tracks of the files found missing since [_window] was started.
  final _missing = <String>{};
  Timer? _window;

  void onIssue(PlaybackIssue issue) {
    switch (issue) {
      case LocalFileMissing(:final trackUuid):
        _missing.add(trackUuid);
        _window ??= Timer(_missingFilesWindow, _tellMissing);
      case PlaybackSourceFailed(trackUuid: final uuid?, :final kind):
        unawaited(_tell(uuid, (name) => _failureText(kind, name)));
      case PlaybackSourceFailed() ||
          PlaybackTaskFailed() ||
          PlaybackEngineCommandFailed():
        break;
    }
  }

  void _tellMissing() {
    final missing = _missing.toList();
    _missing.clear();
    _window = null;
    unawaited(
      _tell(
        missing.length == 1 ? missing.single : null,
        (name) => name != null
            ? 'The downloaded file of $name is missing'
            : countText(
                missing.length,
                'A downloaded file is missing',
                'downloaded files are missing',
              ),
      ),
    );
  }

  /// Shows what [textFor] says with the name of the track; null: nothing.
  Future<void> _tell(
    String? trackUuid,
    String? Function(String? name) textFor,
  ) async {
    final name = trackUuid == null ? null : await _nameOf(trackUuid);
    final text = textFor(name);
    if (text == null || !_ref.mounted) return;
    _ref.read(effectsCommandsProvider).showToast(ToastMessage(text));
  }

  /// Null when this device does not know the track, or not its title.
  Future<String?> _nameOf(String trackUuid) async {
    try {
      final track = await _ref
          .read(browseRepositoryProvider)
          .getTrack(trackUuid);
      final title = track?.title;
      return title == null || title.trim().isEmpty ? null : title;
    } on Object catch (error) {
      developer.log(
        'no name for a playback problem: ${error.runtimeType}',
        name: 'PlaybackProblemToasts',
      );
      return null;
    }
  }

  void dispose() => _window?.cancel();
}

/// What is said of a failed source of the track [name]. Null for a missing
/// file: [LocalFileMissing] is published with it. The track may have played for
/// a while, so no text says that it did not play.
String? _failureText(SourceFailureKind kind, String? name) {
  final track = name ?? 'a track';
  return switch (kind) {
    SourceFailureKind.missingLocalFile ||
    SourceFailureKind.replacedOnServer => null,
    SourceFailureKind.damagedLocalFile =>
      'Playback of the downloaded file of $track failed',
    SourceFailureKind.gone =>
      'Playback of $track failed. It is no longer on the server.',
    SourceFailureKind.transient =>
      'Playback of $track failed. It could not be loaded from the server.',
    SourceFailureKind.unknown =>
      'Playback of $track failed. The reason is not known.',
  };
}
