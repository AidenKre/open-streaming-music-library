import 'dart:async';

import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/history_intent.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/collection_ordering.dart';
import 'package:frontend/repositories/playable_list_repository.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/riverpod.dart';

/// The library's play, queue, download and delete actions on a
/// [LibraryScope]. They hold no state and do not navigate.
///
/// The play and queue actions on a scope find its tracks with
/// `BrowseRepository.getTracksForScope`, passing only whether streams are
/// unavailable now (offline, or the server check failed), and return the
/// outcome of `PlaybackRequests.submit`. Each takes its place in the order of
/// requests when it is called, before its tracks are read. Play and Shuffle
/// replace the queue with an album or artist, and Play also with a picked list
/// or one track; Play Next and Add to Queue enqueue any scope.
abstract interface class LibraryActionControls {
  Future<PlaybackOutcome> playNext(LibraryScope scope);

  Future<PlaybackOutcome> addToQueue(LibraryScope scope);

  /// Takes back the Play next that gave [receipt], as
  /// `QueuePlayer.undoPlayNext` does. Never throws: a failure puts
  /// [undoPlayNextFailedMessage] on the effects queue. Does nothing once the
  /// session has ended.
  Future<void> undoPlayNext(PlayNextReceipt receipt);

  /// Replace the queue with an album or artist [collection] in its canonical
  /// order, or with a picked [TracksScope] in the order given; a [TrackScope]
  /// is a picked list of one (shuffle off for the new session).
  Future<PlaybackOutcome> play(LibraryScope collection);

  /// Replace the queue with [collection] from a random member, followed by a
  /// random permutation of the rest.
  Future<PlaybackOutcome> shuffle(LibraryScope collection);

  /// Play an explicit ordered list (e.g. search results) from
  /// [startIndex].
  Future<PlaybackOutcome> playFromList(
    List<TrackUI> tracks,
    int startIndex, {
    required String source,
  });

  /// A browse row tap: play [album]'s list (or, null, the library's) from
  /// [track], in the list's [CollectionOrdering], keeping the list's
  /// [downloadedOnly] filter so the queue is what the list shows.
  Future<PlaybackOutcome> playQuery(
    TrackUI track, {
    AlbumScope? album,
    required bool downloadedOnly,
  });

  /// Replace the queue with every track of [list], in its order, whatever the
  /// player's shuffle setting. It is no click on a track, artist or album.
  Future<PlaybackOutcome> playList(PlayableList list);

  /// [playList] from a random track, followed by a random permutation of the
  /// rest.
  Future<PlaybackOutcome> shuffleList(PlayableList list);

  /// A tap on [track] in the list of [query]: play the whole list from it,
  /// shuffled behind it when the player's shuffle is on. A track that has left
  /// the list starts nothing.
  Future<PlaybackOutcome> playFrom(ListQuery query, TrackUI track);

  /// Whether anything in [list] can play now, live: it has a track and, while
  /// streams are unavailable, a downloaded one.
  Stream<bool> watchCanPlay(PlayableList list);

  /// Download the scope's missing tracks at the default download quality.
  Future<void> download(LibraryScope scope);

  Future<void> downloadAtQuality(LibraryScope scope, String quality);

  /// Delete the scope's local downloads (never anything on the server).
  Future<void> deleteDownloads(LibraryScope scope);
}

final libraryActionsProvider = Provider<LibraryActionControls>(
  LibraryActions.new,
);

class LibraryActions implements LibraryActionControls {
  LibraryActions(this._ref);

  final Ref _ref;

  // Download and Delete act on the whole collection, offline or not: Delete
  // must reach damaged files and fence queued downloads of every member, and
  // Download fetches the missing members.
  Future<List<TrackUI>> _allMembers(LibraryScope scope) => _ref
      .read(browseRepositoryProvider)
      .getTracksForScope(scope, offline: false);

  @override
  Future<PlaybackOutcome> playNext(LibraryScope scope) =>
      _enqueue(scope, EnqueuePosition.next);

  @override
  Future<PlaybackOutcome> addToQueue(LibraryScope scope) =>
      _enqueue(scope, EnqueuePosition.end);

  @override
  Future<void> undoPlayNext(PlayNextReceipt receipt) async {
    if (!_ref.mounted) return;
    final effects = _ref.read(effectsCommandsProvider);
    final log = _ref.read(failureLogProvider);
    try {
      await _ref.read(queuePlayerProvider.notifier).undoPlayNext(receipt);
    } catch (error, stack) {
      log(
        'Undo of Play next failed',
        name: 'LibraryActions',
        error: error,
        stackTrace: stack,
      );
      effects.showToast(ToastMessage(undoPlayNextFailedMessage(receipt)));
    }
  }

  @override
  Future<PlaybackOutcome> play(LibraryScope collection) => _submitMembers(
    collection,
    PlayOnceRead.new,
    (uuids, intent) => switch (collection) {
      TracksScope() || TrackScope() => PlaySelection(uuids, intent: intent),
      AlbumScope() || ArtistScope() => PlayCollection(
        collection,
        uuids,
        shuffle: ShuffleStart.canonical,
        intent: intent,
      ),
    },
  );

  @override
  Future<PlaybackOutcome> shuffle(LibraryScope collection) => _submitMembers(
    collection,
    PlayOnceRead.new,
    (uuids, intent) => PlayCollection(
      collection,
      uuids,
      shuffle: ShuffleStart.random,
      intent: intent,
    ),
  );

  Future<PlaybackOutcome> _enqueue(
    LibraryScope scope,
    EnqueuePosition position,
  ) => _submitMembers(
    scope,
    EnqueueOnceRead.new,
    (uuids, intent) => Enqueue(uuids, position, intent: intent),
  );

  /// Submits at once the request that [whenRead] makes of a read: the tracks
  /// of [scope] that can play now, then the server binding, then [build]. An
  /// ended session and a pick of nothing are [RejectedEmpty] without
  /// submitting.
  Future<PlaybackOutcome> _submitMembers<T extends PlaybackRequest>(
    LibraryScope scope,
    ReadFirst<T> Function(Future<T> Function() read) whenRead,
    T Function(List<String> uuids, HistoryIntent? intent) build,
  ) async {
    final isEmptyPick = scope is TracksScope && scope.tracks.isEmpty;
    if (!_ref.mounted || isEmptyPick) return const RejectedEmpty();
    final browse = _ref.read(browseRepositoryProvider);
    final readTracks = _readerOfPlayable(
      ({required downloadedOnly}) =>
          browse.getTracksForScope(scope, offline: downloadedOnly),
    );
    return _submitAtPress(
      whenRead(() async {
        final tracks = await readTracks();
        if (!_ref.mounted) throw const NothingToPlay(RejectedEmpty());
        final binding = await _ref
            .read(serverBindingRepositoryProvider)
            .current();
        return build([
          for (final t in tracks) t.uuidId,
        ], HistoryIntent.forScope(scope, binding));
      }),
    );
  }

  @override
  Future<PlaybackOutcome> playFromList(
    List<TrackUI> tracks,
    int startIndex, {
    required String source,
  }) async {
    // A stale tap (the list changed under it) has nothing to start.
    if (startIndex < 0 || startIndex >= tracks.length) {
      return const RejectedEmpty();
    }
    return _ref
        .read(playbackRequestsProvider)
        .submit(
          PlayList(
            [for (final t in tracks) t.uuidId],
            startIndex,
            ListSource(source),
            intent: HistoryIntent.track(tracks[startIndex].uuidId),
          ),
        );
  }

  @override
  Future<PlaybackOutcome> playQuery(
    TrackUI track, {
    AlbumScope? album,
    required bool downloadedOnly,
  }) {
    return _ref
        .read(playbackRequestsProvider)
        .submit(
          PlayQuery(
            source: BrowseSource(
              browseQueueSource(album),
              artistId: album?.artistId,
              albumId: album?.albumId,
            ),
            currentUuid: track.uuidId,
            order: CollectionOrdering.tracksFor(album),
            downloadedOnly: downloadedOnly,
            intent: HistoryIntent.track(track.uuidId),
          ),
        );
  }

  @override
  Future<PlaybackOutcome> playList(PlayableList list) =>
      _playWhole(list, ShuffleStart.canonical);

  @override
  Future<PlaybackOutcome> shuffleList(PlayableList list) =>
      _playWhole(list, ShuffleStart.random);

  Future<PlaybackOutcome> _playWhole(PlayableList list, ShuffleStart shuffle) =>
      _submitListed(
        list,
        (uuids) => PlayWholeList(uuids, _sourceOf(list), shuffle: shuffle),
      );

  @override
  Future<PlaybackOutcome> playFrom(ListQuery query, TrackUI track) {
    final list = QueryList(query);
    return _submitListed(list, (uuids) {
      final start = uuids.indexOf(track.uuidId);
      if (start < 0) throw const NothingToPlay(RejectedEmpty());
      return PlayList(
        uuids,
        start,
        _sourceOf(list),
        intent: HistoryIntent.track(track.uuidId),
      );
    });
  }

  /// Submits at once the request that [build] makes of the tracks of [list]
  /// that can play now.
  Future<PlaybackOutcome> _submitListed(
    PlayableList list,
    ReplaceQueue Function(List<String> uuids) build,
  ) {
    final lists = _ref.read(playableListRepositoryProvider);
    final readUuids = _readerOfPlayable(
      ({required downloadedOnly}) async =>
          await lists.trackUuids(list, downloadedOnly: downloadedOnly) ??
          (throw const NothingToPlay(RejectedExpiredSnapshot())),
    );
    return _submitAtPress(PlayOnceRead(() async => build(await readUuids())));
  }

  /// Submits [request] at once, so that its place in the order of requests is
  /// that of the press. An ended session is [RejectedEmpty].
  Future<PlaybackOutcome> _submitAtPress(ReadFirst request) async {
    final outcome = await _ref.read(playbackRequestsProvider).submit(request);
    return outcome is Failed && !_ref.mounted ? const RejectedEmpty() : outcome;
  }

  /// Reads with [read] what can play now, as of the press: only what is
  /// downloaded when offline or when the server check failed. Throws
  /// [NothingToPlay] when that is nothing.
  Future<List<E>> Function() _readerOfPlayable<E>(
    Future<List<E>> Function({required bool downloadedOnly}) read,
  ) {
    final offline = _ref.read(streamsUnavailableProvider)();
    return () async {
      final playable = await read(downloadedOnly: offline);
      if (playable.isNotEmpty) return playable;
      final elsewhere =
          offline && (await read(downloadedOnly: false)).isNotEmpty;
      throw NothingToPlay(
        elsewhere ? const RejectedUnplayableOffline() : const RejectedEmpty(),
      );
    };
  }

  static QueueSource _sourceOf(PlayableList list) => switch (list) {
    QueryList(query: ListQuery(:final artistId?)) => CollectionSource.of(
      ArtistScope(artistId: artistId),
    ),
    QueryList() => BrowseSource(browseQueueSource(null)),
    RecentlyPlayedList() => const ListSource(recentsQueueSource),
    RankingList() => const ListSource(listeningStatsQueueSource),
  };

  @override
  Stream<bool> watchCanPlay(PlayableList list) {
    final tracks = _ref.read(playableListRepositoryProvider);
    // What a provider listens to is paused once its last listener has gone;
    // what the container listens to never is.
    final container = _ref.container;
    late final StreamController<bool> answers;
    late final ProviderSubscription<bool> unavailable;
    late final StreamSubscription<TracksInList> held;
    TracksInList? latest;
    void answer() {
      if (!_ref.mounted) return;
      if (latest case final tracks?) {
        answers.add(unavailable.read() ? tracks.downloaded : tracks.any);
      }
    }

    answers = StreamController(
      onListen: () {
        unavailable = container.listen(
          streamsUnavailableNowProvider,
          (_, _) => answer(),
        );
        held = tracks.watchTracksIn(list).listen((now) {
          latest = now;
          answer();
        }, onError: answers.addError);
      },
      onCancel: () async {
        unavailable.close();
        await held.cancel();
        unawaited(answers.close());
      },
    );
    return answers.stream.distinct();
  }

  @override
  Future<void> download(LibraryScope scope) async {
    final tracks = await _allMembers(scope);
    if (!_ref.mounted || tracks.isEmpty) return;
    await _ref
        .read(downloadManagerProvider)
        .enqueueTracks(tracks, quality: _ref.read(downloadQualityProvider));
  }

  @override
  Future<void> downloadAtQuality(LibraryScope scope, String quality) async {
    final tracks = await _allMembers(scope);
    if (!_ref.mounted || tracks.isEmpty) return;
    await _ref
        .read(downloadManagerProvider)
        .enqueueTracksAtQuality(tracks, quality: quality);
  }

  @override
  Future<void> deleteDownloads(LibraryScope scope) async {
    final tracks = await _allMembers(scope);
    if (!_ref.mounted || tracks.isEmpty) return;
    await _ref
        .read(downloadManagerProvider)
        .deleteDownloadsForUuids(tracks.map((t) => t.uuidId));
  }
}

/// The queue source of a track tapped in the recents surfaces.
const recentsQueueSource = 'recents';

extension RecentTrackPlay on LibraryActionControls {
  /// A recent track tap: a new single-track queue and one track click.
  Future<PlaybackOutcome> playRecentTrack(TrackUI track) =>
      playFromList([track], 0, source: recentsQueueSource);
}

/// The queue source of a track tapped on the statistics screens.
const listeningStatsQueueSource = 'listening_stats';

extension StatsTrackPlay on LibraryActionControls {
  /// A statistics track tap: a new single-track queue and one track click.
  Future<PlaybackOutcome> playStatsTrack(TrackUI track) =>
      playFromList([track], 0, source: listeningStatsQueueSource);
}

/// Shown when nothing of an item or a collection plays on this device offline.
const nothingPlaysOfflineMessage = 'Nothing here plays offline.';

/// Why playing and queueing are off; null when they are on, or when that is
/// not known yet.
String? playOffReasonOf(PlaybackAvailability availability) =>
    availability.canPlay || availability.isUnknown
    ? null
    : nothingPlaysOfflineMessage;

/// Why a playback request did not play; null when it was accepted or
/// superseded. What an accepted request added to the queue is told by
/// [playbackOutcomeToast].
String? playbackOutcomeMessage(PlaybackOutcome outcome) => switch (outcome) {
  Accepted() || Superseded() => null,
  RejectedEmpty() => 'Nothing to play here right now.',
  RejectedUnplayableOffline() => nothingPlaysOfflineMessage,
  RejectedExpiredSnapshot() => 'This list was out of date. Try again.',
  Failed() => "Couldn't start playback.",
};

/// The toast that says how a playback action went; null when there is nothing
/// to say. Only a failed start offers Try again, which calls [tryAgain]: the
/// other answers would be the same again, that of an expired snapshot until
/// its page has taken a new one. Only a Play next into a running queue offers
/// Undo, which calls [undo] with its receipt.
ToastMessage? playbackOutcomeToast(
  PlaybackOutcome outcome, {
  required void Function() tryAgain,
  required void Function(PlayNextReceipt receipt) undo,
}) {
  if (outcome case Accepted(:final addition?)) {
    return _queueAdditionToast(addition, undo);
  }
  final message = playbackOutcomeMessage(outcome);
  if (message == null) return null;
  return ToastMessage(
    message,
    action: outcome is Failed
        ? ToastAction(.tryAgain, onPressed: tryAgain)
        : null,
  );
}

ToastMessage _queueAdditionToast(
  QueueAddition addition,
  void Function(PlayNextReceipt receipt) undo,
) {
  final QueueAddition(:count, :title) = addition;
  final added = title == null
      ? countText(count, '1 track', 'tracks')
      : '“$title”';
  return switch (addition) {
    PlaysNext(:final receipt, :final playingTitle) => ToastMessage(
      '$added ${count == 1 ? 'plays' : 'play'} next.',
      detail: playingTitle == null ? null : 'After “$playingTitle”.',
      action: ToastAction(.undo, onPressed: () => undo(receipt)),
    ),
    AddedToQueue() => ToastMessage('$added added to the queue.'),
  };
}

/// Shown when an Undo of Play next could not be stored.
String undoPlayNextFailedMessage(PlayNextReceipt receipt) =>
    receipt.itemIds.length == 1
    ? "Couldn't undo. The track stays in the queue."
    : "Couldn't undo. The tracks stay in the queue.";

/// Shown when a Remove from queue could not be stored.
const removeFromQueueFailedMessage =
    "Couldn't remove the track from the queue.";

/// Shown when a Download went through. The downloads wait their turn, so none
/// may have started yet.
String downloadQueuedMessage(LibraryScope scope) =>
    scope is TrackScope ? 'Download queued.' : 'Downloads queued.';

/// Shown when a library menu's Download did not go through. It
/// fails only on a local fault of unknown cause, which a retry is not known
/// to fix, so no "Try again."
String downloadFailedMessage(LibraryScope scope) => scope is TrackScope
    ? trackDownloadFailedMessage
    : "Couldn't queue the downloads.";

/// Shown when the download of one track could not be queued.
const trackDownloadFailedMessage = "Couldn't queue the download.";

/// Shown when every re-download of out-of-date downloads was queued.
const redownloadQueuedMessage = 'Re-download queued';

/// Shown when no re-download could be queued: a damaged or out-of-date
/// download's re-download, or the library menu's damaged re-download.
const redownloadFailedMessage = "Couldn't queue re-download.";

/// The message after a damaged or out-of-date re-download: null when every
/// track was queued, [redownloadFailedMessage] when none was, else how many
/// of them could not be.
String? redownloadResultMessage(({int failed, int total}) r) => r.failed == 0
    ? null
    : r.failed == r.total
    ? redownloadFailedMessage
    : "Couldn't queue re-download for ${formatCount(r.failed)} of "
          '${formatCount(r.total)} tracks.';

/// Shown when a library menu's Delete download(s) did not finish.
String deleteDownloadsFailedMessage(LibraryScope scope) => scope is TrackScope
    ? "Couldn't delete the download."
    : "Couldn't delete the downloads.";

/// The question before [count] downloads are deleted from this device.
ConfirmPrompt deleteDownloadsPrompt(
  int count, {
  required void Function() onConfirm,
  required void Function() onCancel,
}) => ConfirmPrompt(
  title: 'Delete ${countText(count, '1 download', 'downloads')}?',
  body: count == 1
      ? 'It is removed from this device only. The track stays in your library.'
      : 'They are removed from this device only. The tracks stay in your '
            'library.',
  confirmLabel: 'Delete',
  destructive: true,
  onConfirm: onConfirm,
  onCancel: onCancel,
);

/// Awaits an [action] that gives no outcome: null when it went through, else
/// [failure].
Future<String?> failureMessageOf(
  Future<void> Function() action,
  String failure,
) async {
  try {
    await action();
    return null;
  } catch (_) {
    return failure;
  }
}
