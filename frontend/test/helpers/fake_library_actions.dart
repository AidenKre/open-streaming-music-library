import 'dart:async';

import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';

/// Records every library action as `method scope[ extra]`, for widget tests
/// that override `libraryActionsProvider`.
class FakeLibraryActions implements LibraryActionControls {
  final calls = <String>[];

  /// The lists of `playList`, `shuffleList` and `playFrom`, in order.
  final lists = <PlayableList>[];

  bool? _canPlay = true;
  final _canPlayChanges = StreamController<bool>.broadcast();

  /// What [watchCanPlay] answers for every list, live. Null: not known yet.
  set canPlay(bool? canPlay) {
    _canPlay = canPlay;
    if (canPlay != null) _canPlayChanges.add(canPlay);
  }

  /// What [playFromList], [playQuery] and [playFrom] (the row taps) answer.
  PlaybackOutcome playOutcome = const Accepted(1);

  /// What [play], [shuffle], [playList], [shuffleList], [playNext] and
  /// [addToQueue] answer.
  PlaybackOutcome scopeOutcome = const Accepted(1);

  /// What a play or queue action waits for after it was recorded; it throws
  /// the error of this.
  Future<void>? startGate;

  /// What a download or a delete waits for after it was recorded.
  Future<void>? downloadGate;

  /// What a download or a delete throws after it was recorded.
  Error? downloadError;

  static String describe(LibraryScope scope) => switch (scope) {
    AlbumScope(:final artistId, :final albumId) => 'album($artistId,$albumId)',
    ArtistScope(:final artistId) => 'artist($artistId)',
    TrackScope(:final track) => 'track(${track.uuidId})',
    TracksScope(:final tracks) =>
      'tracks(${tracks.map((t) => t.uuidId).join(',')})',
  };

  @override
  Future<PlaybackOutcome> playNext(LibraryScope scope) =>
      _start('playNext ${describe(scope)}', scopeOutcome);

  @override
  Future<PlaybackOutcome> addToQueue(LibraryScope scope) =>
      _start('addToQueue ${describe(scope)}', scopeOutcome);

  @override
  Future<void> undoPlayNext(PlayNextReceipt receipt) async => calls.add(
    'undoPlayNext ${receipt.sessionId} ${receipt.itemIds.join(',')}',
  );

  @override
  Future<PlaybackOutcome> play(LibraryScope collection) =>
      _start('play ${describe(collection)}', scopeOutcome);

  @override
  Future<PlaybackOutcome> shuffle(LibraryScope collection) =>
      _start('shuffle ${describe(collection)}', scopeOutcome);

  @override
  Future<PlaybackOutcome> playFromList(
    List<TrackUI> tracks,
    int startIndex, {
    required String source,
  }) => _start(
    'playFromList ${tracks.map((t) => t.uuidId).join(',')} '
    '@$startIndex $source',
    playOutcome,
  );

  @override
  Future<PlaybackOutcome> playQuery(
    TrackUI track, {
    AlbumScope? album,
    required bool downloadedOnly,
  }) => _start(
    'playQuery ${track.uuidId} ${album == null ? 'library' : describe(album)}'
    ' downloadedOnly=$downloadedOnly',
    playOutcome,
  );

  @override
  Future<PlaybackOutcome> playList(PlayableList list) {
    lists.add(list);
    return _start('playList', scopeOutcome);
  }

  @override
  Future<PlaybackOutcome> shuffleList(PlayableList list) {
    lists.add(list);
    return _start('shuffleList', scopeOutcome);
  }

  @override
  Future<PlaybackOutcome> playFrom(ListQuery query, TrackUI track) {
    lists.add(QueryList(query));
    return _start('playFrom ${track.uuidId}', playOutcome);
  }

  @override
  Stream<bool> watchCanPlay(PlayableList list) => Stream.multi((answers) {
    if (_canPlay case final canPlay?) answers.add(canPlay);
    final changes = _canPlayChanges.stream.listen(answers.add);
    answers.onCancel = changes.cancel;
  });

  @override
  Future<void> download(LibraryScope scope) =>
      _downloadAction('download ${describe(scope)}');

  @override
  Future<void> downloadAtQuality(LibraryScope scope, String quality) =>
      _downloadAction('downloadAtQuality ${describe(scope)} $quality');

  @override
  Future<void> deleteDownloads(LibraryScope scope) =>
      _downloadAction('deleteDownloads ${describe(scope)}');

  Future<PlaybackOutcome> _start(String call, PlaybackOutcome outcome) async {
    calls.add(call);
    if (startGate case final gate?) await gate;
    return outcome;
  }

  Future<void> _downloadAction(String call) async {
    calls.add(call);
    await downloadGate;
    if (downloadError case final error?) throw error;
  }
}
