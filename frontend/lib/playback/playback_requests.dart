import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/history_intent.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/playback/playback_target_resolver.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/playback/saved_queue.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/history/click_recorder.dart';
import 'package:riverpod/riverpod.dart';

/// Where a queue came from (typed, not a free string). Its
/// [sourceType] is what the queue session row records.
sealed class QueueSource {
  const QueueSource();
  String get sourceType;
  int? get artistId => null;
  int? get albumId => null;
}

/// A list of tracks (the library, search results, a single track, recents).
final class ListSource extends QueueSource {
  const ListSource(this.sourceType);
  @override
  final String sourceType;
}

/// Tracks queued with no session to add them to.
final class CustomQueueSource extends QueueSource {
  const CustomQueueSource();
  @override
  String get sourceType => 'custom';
}

/// An album or artist played as a collection; built from its scope.
final class CollectionSource extends QueueSource {
  const CollectionSource._(this.sourceType, this.artistId, this.albumId);

  factory CollectionSource.of(CollectionScope scope) => switch (scope) {
    AlbumScope() => CollectionSource._('album', scope.artistId, scope.albumId),
    ArtistScope() => CollectionSource._('artist', scope.artistId, null),
  };

  @override
  final String sourceType;
  @override
  final int? artistId;
  @override
  final int? albumId;
}

/// Tracks the user picked by hand.
final class SelectionSource extends QueueSource {
  const SelectionSource();
  @override
  String get sourceType => 'selection';
}

enum EnqueuePosition { next, end }

/// A request to the playback model.
sealed class PlaybackRequest {
  const PlaybackRequest({this.intent});
  final HistoryIntent? intent;
}

/// A request that replaces the queue.
sealed class ReplaceQueue extends PlaybackRequest {
  const ReplaceQueue({super.intent});

  /// Whether the player's shuffle switch decides the order.
  bool get followsShuffle;
}

/// Play an explicit ordered list from [startIndex].
final class PlayList extends ReplaceQueue {
  const PlayList(this.uuids, this.startIndex, this.source, {super.intent});
  final List<String> uuids;
  final int startIndex;
  final QueueSource source;
  @override
  bool get followsShuffle => true;
}

/// How a collection request starts: in canonical order, or from a uniformly
/// random member followed by a random permutation of the rest.
enum ShuffleStart { canonical, random }

/// Play tracks of the library in the order given by their own [shuffle] start,
/// not the sticky shuffle.
sealed class PlayMembers extends ReplaceQueue {
  const PlayMembers(this.uuids, {super.intent});
  final List<String> uuids;
  QueueSource get source;
  ShuffleStart get shuffle;
  @override
  bool get followsShuffle => false;
}

/// Play an album or artist: [uuids] is its canonically ordered,
/// availability-filtered membership.
final class PlayCollection extends PlayMembers {
  const PlayCollection(
    this.collection,
    super.uuids, {
    required this.shuffle,
    super.intent,
  });
  final CollectionScope collection;
  @override
  final ShuffleStart shuffle;
  @override
  QueueSource get source => CollectionSource.of(collection);
}

/// Play the tracks the user picked, never shuffled.
final class PlaySelection extends PlayMembers {
  const PlaySelection(super.uuids, {super.intent});
  @override
  QueueSource get source => const SelectionSource();
  @override
  ShuffleStart get shuffle => ShuffleStart.canonical;
}

/// Play every track of a list a page shows.
final class PlayWholeList extends PlayMembers {
  const PlayWholeList(super.uuids, this.source, {required this.shuffle});
  @override
  final QueueSource source;
  @override
  final ShuffleStart shuffle;
}

/// Why a [ReadFirst] has no tracks: [outcome] is how the request ends.
final class NothingToPlay implements Exception {
  const NothingToPlay(this.outcome);
  final PlaybackOutcome outcome;
}

/// Play next / add to queue. With no session, shown or saved from the last
/// run, it starts one (a replacement).
/// Offline, only the tracks that play from a local file are enqueued; none
/// playable is [RejectedUnplayableOffline].
final class Enqueue extends PlaybackRequest {
  const Enqueue(this.uuids, this.position, {super.intent});
  final List<String> uuids;
  final EnqueuePosition position;
}

/// A request whose tracks have yet to be read. It takes its place in the order
/// of requests when it is submitted; only then does [read] give the request
/// itself, with its click. [read] throws [NothingToPlay] when it has no tracks.
sealed class ReadFirst<T extends PlaybackRequest> extends PlaybackRequest {
  const ReadFirst(this.read);
  final Future<T> Function() read;
}

final class PlayOnceRead extends ReadFirst<ReplaceQueue> {
  const PlayOnceRead(super.read);
}

final class EnqueueOnceRead extends ReadFirst<Enqueue> {
  const EnqueueOnceRead(super.read);
}

/// The queue entries one Play next added to a running queue: what an Undo of
/// it takes out again.
final class PlayNextReceipt extends ValueEqual {
  PlayNextReceipt({required this.sessionId, required List<int> itemIds})
    : itemIds = List.unmodifiable(itemIds);

  final int sessionId;

  /// The added entries, in the order they play.
  final List<int> itemIds;

  @override
  List<Object?> get fields => [sessionId, itemIds];
}

/// The entries added by hand that one Clear took out of the queue
/// [sessionId]: what an Undo of it puts back.
final class ClearedQueue extends ValueEqual {
  ClearedQueue({
    required this.sessionId,
    required List<({int itemId, String uuid})> entries,
  }) : entries = List.unmodifiable(entries);

  final int sessionId;

  /// The removed entries, in the order they would have played. Their item ids
  /// tell two Clears of the same tracks apart.
  final List<({int itemId, String uuid})> entries;

  @override
  List<Object?> get fields => [sessionId, entries];
}

/// What an [Enqueue] added to a running queue.
sealed class QueueAddition extends ValueEqual {
  const QueueAddition({required this.count, required this.title});

  /// How many entries were added. Offline this can be fewer than were asked
  /// for.
  final int count;

  /// The title of the one added track; null when it is unknown and when
  /// several were added.
  final String? title;
}

/// Added by Play next.
final class PlaysNext extends QueueAddition {
  PlaysNext(
    this.receipt, {
    super.title,
    this.playingTitle,
    this.waitsForRepeatOne = false,
  }) : super(count: receipt.itemIds.length);

  final PlayNextReceipt receipt;

  /// The title of the track that was playing when the entries were added
  /// behind it; null when it is unknown.
  final String? playingTitle;

  /// Repeat one is on, so the added entries play once it is off.
  final bool waitsForRepeatOne;

  @override
  List<Object?> get fields => [
    count,
    title,
    receipt,
    playingTitle,
    waitsForRepeatOne,
  ];
}

/// Added by Add to queue.
final class AddedToQueue extends QueueAddition {
  const AddedToQueue({required super.count, super.title});

  @override
  List<Object?> get fields => [count, title];
}

/// What an enqueue at [position] added to the running queue [sessionId]: the
/// entries [itemIds], behind the playing entry [playingItemId].
Future<QueueAddition> describeQueueAddition(
  QueueRepository queue,
  int sessionId,
  List<int> itemIds,
  EnqueuePosition position, {
  required int playingItemId,
}) async {
  Future<String?> titleOf(int itemId) async =>
      (await queue.getTrackForItem(sessionId, itemId))?.track.title;
  Future<bool> isRepeatingOne() async {
    final mode = (await queue.getActiveSession())?.repeatMode;
    return mode != null && QueueRepeatMode.stored(mode) == QueueRepeatMode.one;
  }

  final title = itemIds.length == 1 ? await titleOf(itemIds.single) : null;
  return switch (position) {
    EnqueuePosition.next => PlaysNext(
      PlayNextReceipt(sessionId: sessionId, itemIds: itemIds),
      title: title,
      playingTitle: await titleOf(playingItemId),
      waitsForRepeatOne: await isRepeatingOne(),
    ),
    EnqueuePosition.end => AddedToQueue(count: itemIds.length, title: title),
  };
}

/// How the playback core handled a conditional enqueue.
sealed class EnqueueResult {
  const EnqueueResult();
}

final class EnqueueApplied extends EnqueueResult {
  const EnqueueApplied({this.addition});

  /// Null when the queue had ended, so that the first added track became the
  /// current one.
  final QueueAddition? addition;
}

final class EnqueueSuperseded extends EnqueueResult {
  const EnqueueSuperseded();
}

/// How the playback core handled a prepared session's activation:
/// `superseded` when a newer request (or stop) won, `stale` when the
/// prepared session itself is gone (the request ends RejectedEmpty). A
/// failed activation throws (the request ends Failed).
enum ActivationResult { accepted, superseded, stale }

/// How a playback request ended.
sealed class PlaybackOutcome {
  const PlaybackOutcome();
}

final class Accepted extends PlaybackOutcome {
  const Accepted(this.sessionId, {this.addition});
  final int sessionId;

  /// What an [Enqueue] added to a running queue; null when the request
  /// started playback instead.
  final QueueAddition? addition;
  @override
  String toString() => 'Accepted($sessionId)';
}

final class Superseded extends PlaybackOutcome {
  const Superseded();
  @override
  String toString() => 'Superseded';
}

final class RejectedEmpty extends PlaybackOutcome {
  const RejectedEmpty();
  @override
  String toString() => 'RejectedEmpty';
}

/// Only downloads can play now, and nothing of what was asked for is one that
/// does.
final class RejectedUnplayableOffline extends PlaybackOutcome {
  const RejectedUnplayableOffline({required this.isOffline});

  /// False when the app is online and the server could not be checked.
  final bool isOffline;
  @override
  String toString() => 'RejectedUnplayableOffline';
}

/// The list to play was a snapshot of the history that has expired. The queue
/// stays as it was; the page can take a new snapshot.
final class RejectedExpiredSnapshot extends PlaybackOutcome {
  const RejectedExpiredSnapshot();
  @override
  String toString() => 'RejectedExpiredSnapshot';
}

final class Failed extends PlaybackOutcome {
  const Failed(this.error, {this.isAdding = false});
  final Object error;

  /// Whether it was an [Enqueue] that failed.
  final bool isAdding;
  @override
  String toString() => 'Failed($error)';
}

/// The one playback entry point.
///
/// A replacement request ([ReplaceQueue], the no-session [Enqueue]) is
/// admitted with a new request revision (the newest wins), prepares an
/// inactive session outside the playback lane (sticky shuffle applies at
/// creation), resolves where it lands under the offline policy (publishing
/// the issues it finds, on rejection too), and only then asks the core to
/// activate it. A rejected, superseded or failed request discards its
/// prepared session and leaves the current queue, status and audio
/// untouched. An Enqueue takes its place in the same admission order: it
/// waits for every earlier request and targets the session they produced;
/// a replacement (or stop) admitted after it supersedes it, including one
/// admitted while its offline file checks run.
///
/// [submit] is the one place that records a click: one per accepted request
/// with an intent, outside the playback lane, never awaited by playback.
///
/// [PlayMembers] ignore sticky shuffle: they follow their own [ShuffleStart]
/// (canonical, or a full random permutation from the injected generator
/// written before activation) and keep the current repeat mode. The caller
/// resolves the tracks; the playback model never queries the library.
/// [ReadFirst] brings that read with it, which runs once the request is
/// admitted: a request or stop that comes during it is newer.
class PlaybackRequests {
  PlaybackRequests(this._ref);
  final Ref _ref;
  Future<void> _replacements = Future<void>.value();

  QueuePlayer get _player => _ref.read(queuePlayerProvider.notifier);
  QueueRepository get _queue => _ref.read(queueRepositoryProvider);

  Future<PlaybackOutcome> submit(PlaybackRequest request) async {
    var intent = request.intent;
    final PlaybackOutcome outcome;
    try {
      outcome = await _submit(request, (read) => intent = read.intent);
    } catch (error, stack) {
      if (_ref.mounted) {
        _ref.read(failureLogProvider)(
          'Playback request failed',
          name: 'PlaybackRequests',
          error: error,
          stackTrace: stack,
        );
      }
      return Failed(
        error,
        isAdding: switch (request) {
          Enqueue() || EnqueueOnceRead() => true,
          ReplaceQueue() || PlayOnceRead() => false,
        },
      );
    }
    if (intent case final clicked? when outcome is Accepted) {
      unawaited(
        _ref
            .read(clickRecorderProvider)
            .record(clicked)
            .catchError(
              (Object error) => developer.log(
                'Click not recorded',
                name: 'PlaybackRequests',
                error: error,
              ),
            ),
      );
    }
    return outcome;
  }

  /// Plays the entry [entryId] of the queue and gives how that went.
  Future<PlaybackOutcome> playEntry(int entryId) async =>
      await _player.skipToTrack(entryId)
      ? const Superseded()
      : _nothingPlayable();

  /// [onRead] hears of the request that a [ReadFirst] turns out to be.
  Future<PlaybackOutcome> _submit(
    PlaybackRequest request,
    void Function(PlaybackRequest read) onRead,
  ) async {
    Future<T> readFirst<T extends PlaybackRequest>(ReadFirst<T> first) async {
      final read = await first.read();
      onRead(read);
      return read;
    }

    return switch (request) {
      PlayList(uuids: []) ||
      PlayMembers(uuids: []) ||
      Enqueue(uuids: []) => const RejectedEmpty(),
      Enqueue() => await _enqueue(() async => request),
      EnqueueOnceRead() => await _enqueue(() => readFirst(request)),
      ReplaceQueue() => await _replace(() async => request),
      PlayOnceRead() => await _replace(() => readFirst(request)),
    };
  }

  /// Creates the inactive session of [request]. [stickyShuffle] and
  /// [repeatMode] are the player's.
  Future<int> _prepare(
    ReplaceQueue request,
    bool stickyShuffle,
    QueueRepeatMode repeatMode,
  ) async => switch (request) {
    PlayList(:final source) => await _queue.createSessionFromExplicitList(
      sourceType: source.sourceType,
      sourceArtistId: source.artistId,
      sourceAlbumId: source.albumId,
      trackUuids: request.uuids,
      currentIndex: request.startIndex,
      repeatMode: repeatMode,
      shuffleEnabled: stickyShuffle,
      activate: false,
    ),
    PlayMembers(:final source, :final uuids, :final shuffle) =>
      await _prepareMembers(source, uuids, shuffle, repeatMode),
  };

  Future<int> _prepareMembers(
    QueueSource source,
    List<String> uuids,
    ShuffleStart shuffle,
    QueueRepeatMode repeatMode,
  ) {
    final random = shuffle == ShuffleStart.random;
    return _queue.createSessionFromExplicitList(
      sourceType: source.sourceType,
      sourceArtistId: source.artistId,
      sourceAlbumId: source.albumId,
      trackUuids: uuids,
      currentIndex: 0,
      repeatMode: repeatMode,
      shuffleEnabled: random,
      playOrder: random
          ? _ref
                .read(queueOrderManagerProvider)
                .initializeShuffled(List.generate(uuids.length, (i) => i))
          : null,
      activate: false,
    );
  }

  Future<PlaybackOutcome> _enqueue(Future<Enqueue> Function() read) async {
    // The add is timed from its submission (the grace after the end).
    final sinceSubmitted = _ref.read(clockProvider).stopwatch();
    final admittedAt = _player.requestRevision;
    // One admission order: behind every earlier request, Enqueues included
    // (a second no-session Enqueue then targets the queue the first made).
    final settled = Completer<void>();
    final earlier = _replacements;
    _replacements = Future.wait([earlier, settled.future]);
    _pendingEnqueues++;
    try {
      await earlier;
      return await _enqueueAdmitted(read, admittedAt, sinceSubmitted);
    } finally {
      settled.complete();
      if (--_pendingEnqueues == 0) _enqueueFallbackRevisions.clear();
    }
  }

  /// Revisions admitted by Enqueues starting a queue: an Enqueue submitted
  /// before them is older, so they never supersede a later Enqueue.
  final _enqueueFallbackRevisions = <int>{};
  int _pendingEnqueues = 0;

  bool _supersededSince(int admittedAt) {
    for (var r = admittedAt + 1; r <= _player.requestRevision; r++) {
      if (!_enqueueFallbackRevisions.contains(r)) return true;
    }
    return false;
  }

  Future<PlaybackOutcome> _enqueueAdmitted(
    Future<Enqueue> Function() read,
    int admittedAt,
    MonotonicStopwatch sinceSubmitted,
  ) async {
    // A replacement (or stop) admitted since the submission wins, whether or
    // not it has activated yet; an earlier Enqueue's own start is not newer.
    if (_supersededSince(admittedAt)) return const Superseded();
    // Whether a queue was shown when the Enqueue was admitted: one that
    // vanished during the read or the offline filter lost all its tracks.
    final hadSession = _ref.read(queuePlayerProvider).queue.sessionId != null;
    final Enqueue request;
    try {
      request = await read();
    } catch (error) {
      if (_supersededSince(admittedAt)) return const Superseded();
      if (_rejectionOf(error) case final rejection?) return rejection;
      rethrow;
    }
    if (_supersededSince(admittedAt)) return const Superseded();
    var uuids = request.uuids;
    if (_ref.read(streamsUnavailableProvider)()) {
      // With or without an active queue: only what plays from a local file, by
      // the resolver's own rule, before any queue is started.
      final filtered = await _ref
          .read(playbackTargetResolverProvider)
          .filterPlayableOffline(uuids);
      // Re-checked after every await: a replacement or stop admitted
      // meanwhile wins.
      if (_supersededSince(admittedAt)) {
        await _player.reportIssues(filtered.issues, publish: false);
        return const Superseded();
      }
      await _player.reportIssues(filtered.issues);
      if (_supersededSince(admittedAt)) return const Superseded();
      if (filtered.playable.isEmpty) return _nothingPlayable();
      uuids = filtered.playable;
    }
    var sessionId = _ref.read(queuePlayerProvider).queue.sessionId;
    // A queue that is gone is not a reason to start one.
    if (sessionId == null && hadSession) return const Superseded();
    // The queue of the last run may not be shown yet.
    sessionId ??= await SavedQueue.sessionIdIn(_queue);
    if (_supersededSince(admittedAt)) return const Superseded();
    if (sessionId == null) {
      // No queue to add to: start one; a replacement like any other.
      return _replace(
        () async => PlayList(uuids, 0, const CustomQueueSource()),
        onAdmitted: _enqueueFallbackRevisions.add,
      );
    }
    final result = await _player.enqueue(
      uuids,
      request.position,
      expectedSessionId: sessionId,
      sinceSubmitted: sinceSubmitted,
    );
    return switch (result) {
      EnqueueApplied(:final addition) => Accepted(
        sessionId,
        addition: addition,
      ),
      EnqueueSuperseded() => const Superseded(),
    };
  }

  Future<PlaybackOutcome> _replace(
    Future<ReplaceQueue> Function() read, {
    void Function(int revision)? onAdmitted,
  }) async {
    final player = _player;
    final revision = player.admitReplacement();
    onAdmitted?.call(revision);
    final settled = Completer<void>();
    final previous = _replacements;
    _replacements = Future.wait([previous, settled.future]);
    int? prepared;
    try {
      await _pruneBeforePreparing();
      final ReplaceQueue request;
      try {
        request = await read();
        // Nothing is written that a newer request would have to wait for.
        if (!player.isCurrentRequest(revision)) return const Superseded();
        final AudioState(:shuffle, :queue) = _ref.read(queuePlayerProvider);
        prepared = await _prepare(request, shuffle.shuffleOn, queue.repeatMode);
      } catch (error) {
        if (!player.isCurrentRequest(revision)) return const Superseded();
        if (_rejectionOf(error) case final rejection?) return rejection;
        rethrow;
      }
      final sessionId = prepared;
      if (!player.isCurrentRequest(revision)) {
        await _discard(sessionId);
        return const Superseded();
      }
      // A removal between resolving and activating makes the activation
      // stale: re-resolve (bounded) or end empty.
      int? previousPlayPosition;
      for (var attempt = 0; attempt <= _maxReResolves; attempt++) {
        final landing = await _resolveLanding(
          sessionId,
          revision,
          previousPlayPosition: previousPlayPosition,
        );
        if (landing.outcome != null) {
          await _discard(sessionId);
          return landing.outcome!;
        }
        final target = landing.target!;
        previousPlayPosition = target.entry.playPosition;
        try {
          await _queue.setPreparedCurrentItem(
            sessionId,
            target.entry.itemId,
            target.entry.playPosition,
          );
        } on PreparedSessionGone {
          continue; // the target is gone: re-resolve
        }
        final result = await player.activatePreparedSession(
          sessionId,
          target,
          requestRevision: revision,
          followsShuffle: request.followsShuffle,
        );
        if (result == ActivationResult.accepted) return Accepted(sessionId);
        if (result == ActivationResult.stale) continue;
        await _discard(sessionId);
        return const Superseded();
      }
      // A prepared session that vanished is unavailable, not superseded.
      await _discard(sessionId);
      return const RejectedEmpty();
    } catch (error) {
      final sessionId = prepared;
      if (sessionId != null) await _discard(sessionId);
      rethrow;
    } finally {
      settled.complete();
    }
  }

  /// How a request ends when reading its tracks or preparing its queue threw
  /// [error]; null when that is a failure.
  static PlaybackOutcome? _rejectionOf(Object error) => switch (error) {
    NothingToQueue() => const RejectedEmpty(),
    NothingToPlay(:final outcome) => outcome,
    _ => null,
  };

  /// Nothing is prepared before this scope's startup prune, which would delete
  /// the prepared session.
  Future<void> _pruneBeforePreparing() async {
    try {
      await _queue.pruneInactiveSessionsOnce();
    } on BindingFencedException {
      // No session store: preparing fails the same way.
    }
  }

  static const _maxReResolves = 2;

  /// Resolves where the prepared session lands: a target, or the outcome
  /// that ends the request (superseded, empty, unplayable offline). On a
  /// retry, a current item that was removed is replaced by the entry now at
  /// the previous target's play position (its successor).
  Future<({PlaybackTarget? target, PlaybackOutcome? outcome})> _resolveLanding(
    int sessionId,
    int revision, {
    int? previousPlayPosition,
  }) async {
    final player = _player;
    final snapshot = await _queue.getSessionSnapshot(sessionId);
    var preferred = snapshot?.currentItem;
    if (snapshot != null &&
        previousPlayPosition != null &&
        snapshot.session.currentItemId == null) {
      final successor = await _queue.getPlaybackEntries(
        sessionId,
        startPlayPosition: previousPlayPosition,
        limit: 1,
      );
      if (successor.isNotEmpty) preferred = successor.first;
    }
    if (snapshot == null || preferred == null) {
      return (target: null, outcome: const RejectedEmpty());
    }
    final offline = _ref.read(streamsUnavailableProvider)();
    final resolution = await _ref
        .read(playbackTargetResolverProvider)
        .resolveStart(
          sessionId: sessionId,
          preferredItemId: preferred.itemId,
          totalCount: snapshot.totalCount,
          offline: offline,
        );
    if (!player.isCurrentRequest(revision)) {
      // Superseded while resolving: no issues reported, but a confirmed
      // missing download is still reconciled.
      await player.reportIssues(resolution.issues, publish: false);
      return (target: null, outcome: const Superseded());
    }
    // Published (and confirmed missing downloads reconciled) before the
    // activation reads its entries.
    await player.reportIssues(resolution.issues);
    final target = resolution.target;
    if (target == null) {
      return (
        target: null,
        outcome: offline ? _nothingPlayable() : const RejectedEmpty(),
      );
    }
    return (target: target, outcome: null);
  }

  RejectedUnplayableOffline _nothingPlayable() =>
      RejectedUnplayableOffline(isOffline: _ref.read(offlineModeProvider));

  Future<void> _discard(int sessionId) async {
    try {
      await _queue.discardSession(sessionId);
    } catch (_) {
      // Pruned at the next startup.
    }
  }
}

final playbackRequestsProvider = Provider<PlaybackRequests>(
  PlaybackRequests.new,
);
