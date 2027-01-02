import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/download_manager.dart' show DownloadResult;
import 'package:frontend/services/library_actions.dart';

/// Records every library action as `method scope[ extra]`, for widget tests
/// that override `libraryActionsProvider`. What takes only the downloaded
/// tracks ends with ' downloaded'.
class FakeLibraryActions implements LibraryActionControls {
  final calls = <String>[];

  /// The lists of `playList`, `shuffleList` and `playFrom`, in order.
  final lists = <PlayableList>[];

  /// What [playFromList] and [playFrom] (the row taps) answer.
  PlaybackOutcome playOutcome = const Accepted(1);

  /// What [play], [shuffle], [playList], [shuffleList], [playNext] and
  /// [addToQueue] answer.
  PlaybackOutcome scopeOutcome = const Accepted(1);

  /// What a play or queue action waits for after it was recorded; it throws
  /// the error of this.
  Future<void>? startGate;

  /// What a download of a scope answers: that all its tracks are queued, where
  /// an album and an artist have two.
  DownloadResult? Function(LibraryScope scope) downloadResult = (scope) => (
    queued: switch (scope) {
      TrackScope() => 1,
      TracksScope(:final tracks) => tracks.length,
      CollectionScope() => 2,
    },
    underWay: 0,
  );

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
  Future<PlaybackOutcome> playNext(
    LibraryScope scope, {
    bool downloadedOnly = false,
  }) => _startScope('playNext', scope, downloadedOnly);

  @override
  Future<PlaybackOutcome> addToQueue(
    LibraryScope scope, {
    bool downloadedOnly = false,
  }) => _startScope('addToQueue', scope, downloadedOnly);

  /// Recorded as `play`, `playNext` or `addToQueue` of the tracks it read; a
  /// pick of nothing is not recorded.
  @override
  Future<PlaybackOutcome> startPicked(
    PickedStart start,
    Future<List<TrackUI>> Function() readPicked,
  ) async {
    final tracks = await readPicked();
    if (tracks.isEmpty) return const RejectedEmpty();
    return _startScope(start.name, TracksScope(tracks), false);
  }

  @override
  Future<void> undoPlayNext(PlayNextReceipt receipt) async => calls.add(
    'undoPlayNext ${receipt.sessionId} ${receipt.itemIds.join(',')}',
  );

  @override
  Future<PlaybackOutcome> play(
    LibraryScope scope, {
    bool downloadedOnly = false,
  }) => _startScope('play', scope, downloadedOnly);

  @override
  Future<PlaybackOutcome> shuffle(
    CollectionScope collection, {
    bool downloadedOnly = false,
  }) => _startScope('shuffle', collection, downloadedOnly);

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
  Future<DownloadResult?> download(LibraryScope scope) async {
    await _downloadAction('download ${describe(scope)}');
    return downloadResult(scope);
  }

  @override
  Future<DownloadResult?> downloadAtQuality(
    LibraryScope scope,
    String quality,
  ) async {
    await _downloadAction('downloadAtQuality ${describe(scope)} $quality');
    return downloadResult(scope);
  }

  @override
  Future<void> deleteDownloads(LibraryScope scope) =>
      _downloadAction('deleteDownloads ${describe(scope)}');

  Future<PlaybackOutcome> _startScope(
    String method,
    LibraryScope scope,
    bool downloadedOnly,
  ) => _start(
    '$method ${describe(scope)}${downloadedOnly ? ' downloaded' : ''}',
    scopeOutcome,
  );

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
