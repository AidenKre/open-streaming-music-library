import 'dart:async';

import 'package:frontend/models/count_text.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/services/activity/track_toast.dart';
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
        unawaited(
          showTrackToast(_ref, uuid, (name) => _failureText(kind, name)),
        );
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
      showTrackToast(
        _ref,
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
