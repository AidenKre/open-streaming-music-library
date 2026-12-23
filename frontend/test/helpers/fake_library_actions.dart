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

  /// What [watchCanPlay] answers for every list.
  bool canPlay = true;

  /// What [playFromList], [playQuery] and [playFrom] (the row taps) answer.
  PlaybackOutcome playOutcome = const Accepted(1);

  /// What [play], [shuffle], [playList], [shuffleList], [playNext] and
  /// [addToQueue] answer.
  PlaybackOutcome scopeOutcome = const Accepted(1);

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
  Future<PlaybackOutcome> playNext(LibraryScope scope) async {
    calls.add('playNext ${describe(scope)}');
    return scopeOutcome;
  }

  @override
  Future<PlaybackOutcome> addToQueue(LibraryScope scope) async {
    calls.add('addToQueue ${describe(scope)}');
    return scopeOutcome;
  }

  @override
  Future<void> undoPlayNext(PlayNextReceipt receipt) async => calls.add(
    'undoPlayNext ${receipt.sessionId} ${receipt.itemIds.join(',')}',
  );

  @override
  Future<PlaybackOutcome> play(LibraryScope collection) async {
    calls.add('play ${describe(collection)}');
    return scopeOutcome;
  }

  @override
  Future<PlaybackOutcome> shuffle(LibraryScope collection) async {
    calls.add('shuffle ${describe(collection)}');
    return scopeOutcome;
  }

  @override
  Future<PlaybackOutcome> playFromList(
    List<TrackUI> tracks,
    int startIndex, {
    required String source,
  }) async {
    calls.add(
      'playFromList ${tracks.map((t) => t.uuidId).join(',')} '
      '@$startIndex $source',
    );
    return playOutcome;
  }

  @override
  Future<PlaybackOutcome> playQuery(
    TrackUI track, {
    AlbumScope? album,
    required bool downloadedOnly,
  }) async {
    calls.add(
      'playQuery ${track.uuidId} ${album == null ? 'library' : describe(album)}'
      ' downloadedOnly=$downloadedOnly',
    );
    return playOutcome;
  }

  @override
  Future<PlaybackOutcome> playList(PlayableList list) async {
    calls.add('playList');
    lists.add(list);
    return scopeOutcome;
  }

  @override
  Future<PlaybackOutcome> shuffleList(PlayableList list) async {
    calls.add('shuffleList');
    lists.add(list);
    return scopeOutcome;
  }

  @override
  Future<PlaybackOutcome> playFrom(ListQuery query, TrackUI track) async {
    calls.add('playFrom ${track.uuidId}');
    lists.add(QueryList(query));
    return playOutcome;
  }

  @override
  Stream<bool> watchCanPlay(PlayableList list) => Stream.value(canPlay);

  @override
  Future<void> download(LibraryScope scope) =>
      _downloadAction('download ${describe(scope)}');

  @override
  Future<void> downloadAtQuality(LibraryScope scope, String quality) =>
      _downloadAction('downloadAtQuality ${describe(scope)} $quality');

  @override
  Future<void> deleteDownloads(LibraryScope scope) =>
      _downloadAction('deleteDownloads ${describe(scope)}');

  Future<void> _downloadAction(String call) async {
    calls.add(call);
    await downloadGate;
    if (downloadError case final error?) throw error;
  }
}
