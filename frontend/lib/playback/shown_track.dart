import 'dart:async';

import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/repositories/queue_repository.dart';

/// Hears of every change of what is stored of the queue entry that is shown.
class ShownTrackWatch {
  ShownTrackWatch(this._queue, this._onRead, this._reportFailure);

  final QueueRepository _queue;
  final void Function(QueueTrackEntry entry) _onRead;
  final void Function(String task, Object error, StackTrace stack)
  _reportFailure;

  int? _itemId;

  /// What was last read of the shown entry, null before its first read.
  QueueTrackEntry? get stored => _stored;
  QueueTrackEntry? _stored;
  StreamSubscription<QueueTrackEntry?>? _changes;

  /// Watches the entry [shown] stands on, and no other any more.
  void follow(QueueSlice shown) {
    final QueueSlice(:sessionId, currentItemId: itemId) = shown;
    if (itemId == _itemId) return;
    close();
    if (sessionId == null || itemId == null) return;
    _itemId = itemId;
    _changes = _queue.watchTrackForItem(sessionId, itemId).listen(
      (entry) {
        _stored = entry;
        if (entry != null) _onRead(entry);
      },
      onError: (Object error, StackTrace stack) =>
          _reportFailure('shown track', error, stack),
    );
  }

  void close() {
    unawaited(_changes?.cancel());
    _changes = null;
    _itemId = null;
    _stored = null;
  }
}

/// What the app and the media controls show of [track], or open from it.
Object? _shownOf(TrackUI? track) => track == null
    ? null
    : (
        track.title,
        track.artist,
        track.artistId,
        track.album,
        track.albumId,
        track.hasAlbumArt,
        track.coverArtId,
        track.duration,
        track.codec,
        track.isDownloaded,
        track.downloadedCodec,
      );

extension ShownEntry on AudioState {
  /// Whether [track] would look no different from the one that is shown.
  bool shows(TrackUI track) =>
      _shownOf(playback.currentTrack) == _shownOf(track);

  /// This state standing on [entry], [position] into it. The engine has not
  /// measured its length yet.
  AudioState showing(
    QueueTrackEntry entry, {
    Duration position = Duration.zero,
  }) => copyWith(
    playback: playback.copyWith(
      currentTrack: entry.track,
      position: position,
      catalogDuration: durationOfSeconds(entry.track.duration),
      measuredDuration: null,
    ),
    queue: queue.copyWith(
      currentItemId: entry.itemId,
      currentPlayPosition: entry.playPosition,
    ),
  );

  /// As [showing], but an entry that is shown already stays where it plays,
  /// with the length the engine measured.
  AudioState refreshed(QueueTrackEntry entry) {
    if (entry.itemId != queue.currentItemId) return showing(entry);
    final now = showing(entry, position: playback.position);
    return now.copyWith(
      playback: now.playback.copyWith(
        measuredDuration: playback.measuredDuration,
      ),
    );
  }
}
