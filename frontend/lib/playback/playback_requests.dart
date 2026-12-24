import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/database/database.dart' show OrderParameter;
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/history_intent.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/playback/playback_target_resolver.dart';
import 'package:frontend/playback/queue_player.dart';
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

/// An explicit ordered list (search results, a single track, recents).
final class ListSource extends QueueSource {
  const ListSource(this.sourceType);
  @override
  final String sourceType;
}

/// A browse query (library, artist or album list).
final class BrowseSource extends QueueSource {
  const BrowseSource(this.sourceType, {this.artistId, this.albumId});
  @override
  final String sourceType;
  @override
  final int? artistId;
  @override
  final int? albumId;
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

  /// Only an album or artist scope names a collection; any other scope is a
  /// programming error.
  factory CollectionSource.of(LibraryScope scope) => switch (scope) {
    AlbumScope() => CollectionSource._('album', scope.artistId, scope.albumId),
    ArtistScope() => CollectionSource._('artist', scope.artistId, null),
    _ => throw ArgumentError.value(
      scope,
      'collection',
      'not an album or artist scope',
    ),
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

/// Play an explicit ordered list from [startIndex] (a replacement).
final class PlayList extends PlaybackRequest {
  const PlayList(this.uuids, this.startIndex, this.source, {super.intent});
  final List<String> uuids;
  final int startIndex;
  final QueueSource source;
}

/// Play a browse query from [currentUuid] (a replacement).
final class PlayQuery extends PlaybackRequest {
  const PlayQuery({
    required this.source,
    required this.currentUuid,
    this.order = const [],
    this.downloadedOnly = false,
    super.intent,
  });
  final BrowseSource source;
  final String currentUuid;
  final List<OrderParameter> order;
  final bool downloadedOnly;
}

/// How a collection request starts: in canonical order, or from a uniformly
/// random member followed by a random permutation of the rest.
enum ShuffleStart { canonical, random }

/// Play tracks of the library (a replacement) in the order given by their own
/// [shuffle] start, not the sticky shuffle.
sealed class PlayMembers extends PlaybackRequest {
  const PlayMembers(this.uuids, {super.intent});
  final List<String> uuids;
  QueueSource get source;
  ShuffleStart get shuffle;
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
  final LibraryScope collection;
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

/// Reads the uuids of a whole list in its order, at least one. Throws
/// [NothingToPlay] when the list gives none.
typedef ListReader = Future<List<String>> Function();

/// Why a [ListReader] gave no tracks: [outcome] is how the request ends.
final class NothingToPlay implements Exception {
  const NothingToPlay(this.outcome);
  final PlaybackOutcome outcome;
}

/// Play a list a page shows (a replacement). It takes its place in the order
/// of requests when it is submitted, and only then does [read] give the tracks.
sealed class PlayPageList extends PlaybackRequest {
  const PlayPageList(this.read, this.source, {super.intent});
  final ListReader read;
  final QueueSource source;
}

/// Play every track of the list by its own [shuffle] start, not the sticky
/// shuffle.
final class PlayWholeList extends PlayPageList {
  const PlayWholeList(super.read, super.source, {required this.shuffle});
  final ShuffleStart shuffle;
}

/// Play the list from the track [startUuid]; a list without it starts nothing.
final class PlayListFrom extends PlayPageList {
  const PlayListFrom(
    super.read,
    super.source, {
    required this.startUuid,
    super.intent,
  });
  final String startUuid;
}

/// Play next / add to queue. With no session it starts one (a replacement).
/// Offline, into an active queue, only the members that play from a local
/// file are enqueued; none playable is [RejectedUnplayableOffline].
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

final class PlayOnceRead extends ReadFirst<PlayMembers> {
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
  PlaysNext(this.receipt, {super.title, this.playingTitle})
    : super(count: receipt.itemIds.length);

  final PlayNextReceipt receipt;

  /// The title of the track that was playing when the entries were added
  /// behind it; null when it is unknown.
  final String? playingTitle;

  @override
  List<Object?> get fields => [receipt, title, playingTitle];
}

/// Added by Add to queue.
final class AddedToQueue extends QueueAddition {
  const AddedToQueue({required super.count, super.title});

  @override
  List<Object?> get fields => [count, title];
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

final class RejectedUnplayableOffline extends PlaybackOutcome {
  const RejectedUnplayableOffline();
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
  const Failed(this.error);
  final Object error;
  @override
  String toString() => 'Failed($error)';
}

/// The one playback entry point.
///
/// A replacement request (PlayList, PlayQuery, the no-session Enqueue) is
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
/// [PlayMembers] and [PlayWholeList] ignore sticky shuffle: they follow their
/// own [ShuffleStart] (canonical, or a full random permutation from the
/// injected generator written before activation) and keep the current repeat
/// mode. The caller resolves the tracks; the playback model never queries the
/// library. [PlayPageList] and [ReadFirst] bring that read with them, which
/// runs once the request is admitted: a request or stop that comes during it
/// is newer.
class PlaybackRequests {
  PlaybackRequests(this._ref);
  final Ref _ref;
  Future<void> _replacements = Future<void>.value();

  QueuePlayer get _player => _ref.read(queuePlayerProvider.notifier);
  QueueRepository get _queue => _ref.read(queueRepositoryProvider);

  Future<PlaybackOutcome> submit(PlaybackRequest request) async {
    var intent = request.intent;
    final outcome = await _submit(request, (read) => intent = read.intent);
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

    try {
      return switch (request) {
        PlayList(:final uuids, :final startIndex, :final source) =>
          await _replace(
            empty: uuids.isEmpty,
            prepare: (shuffle, repeat) =>
                _prepareFrom(startIndex, uuids, source, shuffle, repeat),
          ),
        PlayListFrom(:final read, :final startUuid, :final source) =>
          await _replace(
            empty: false,
            prepare: (shuffle, repeat) async {
              final uuids = await read();
              final start = uuids.indexOf(startUuid);
              if (start < 0) throw const NothingToPlay(RejectedEmpty());
              return _prepareFrom(start, uuids, source, shuffle, repeat);
            },
          ),
        PlayQuery() => await _replace(
          empty: false,
          prepare: (shuffle, repeat) => _queue.createSessionFromQuery(
            sourceType: request.source.sourceType,
            sourceArtistId: request.source.artistId,
            sourceAlbumId: request.source.albumId,
            currentUuid: request.currentUuid,
            orderBy: request.order,
            repeatMode: repeat,
            shuffleEnabled: shuffle,
            // Offline a browse queue holds only what can play.
            downloadedOnly:
                request.downloadedOnly ||
                _ref.read(streamsUnavailableProvider)(),
            activate: false,
          ),
        ),
        Enqueue(uuids: []) => const RejectedEmpty(),
        Enqueue() => await _enqueue(() async => request),
        EnqueueOnceRead() => await _enqueue(() => readFirst(request)),
        // A scope that is no collection fails here, before it is admitted.
        PlayMembers(:final source, :final uuids, :final shuffle) =>
          await _replace(
            empty: uuids.isEmpty,
            prepare: (_, repeat) =>
                _prepareMembers(source, uuids, shuffle, repeat),
          ),
        PlayOnceRead() => await _replace(
          empty: false,
          prepare: (_, repeat) async {
            final PlayMembers(:source, :uuids, :shuffle) = await readFirst(
              request,
            );
            return _prepareMembers(source, uuids, shuffle, repeat);
          },
        ),
        PlayWholeList(:final read, :final source, :final shuffle) =>
          await _replace(
            empty: false,
            prepare: (_, repeat) async =>
                _prepareMembers(source, await read(), shuffle, repeat),
          ),
      };
    } catch (error, stack) {
      if (_ref.mounted) {
        _ref.read(failureLogProvider)(
          'Playback request failed',
          name: 'PlaybackRequests',
          error: error,
          stackTrace: stack,
        );
      }
      return Failed(error);
    }
  }

  Future<int> _prepareFrom(
    int startIndex,
    List<String> uuids,
    QueueSource source,
    bool shuffle,
    String repeatMode,
  ) => _queue.createSessionFromExplicitList(
    sourceType: source.sourceType,
    sourceArtistId: source.artistId,
    sourceAlbumId: source.albumId,
    trackUuids: uuids,
    currentIndex: startIndex,
    repeatMode: repeatMode,
    shuffleEnabled: shuffle,
    activate: false,
  );

  Future<int> _prepareMembers(
    QueueSource source,
    List<String> uuids,
    ShuffleStart shuffle,
    String repeatMode,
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
    // Whether a queue existed when the Enqueue was admitted: one that
    // vanished during the read or the offline filter was stopped.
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
      if (filtered.playable.isEmpty) return const RejectedUnplayableOffline();
      uuids = filtered.playable;
    }
    final sessionId = _ref.read(queuePlayerProvider).queue.sessionId;
    // A stopped queue is not a reason to start one.
    if (sessionId == null && hadSession) return const Superseded();
    if (sessionId == null) {
      // No queue to add to: start one; a replacement like any other.
      return _replace(
        onAdmitted: _enqueueFallbackRevisions.add,
        empty: false,
        prepare: (shuffle, repeat) => _queue.createSessionFromExplicitList(
          sourceType: const CustomQueueSource().sourceType,
          trackUuids: uuids,
          repeatMode: repeat,
          shuffleEnabled: shuffle,
          activate: false,
        ),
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

  Future<PlaybackOutcome> _replace({
    void Function(int revision)? onAdmitted,
    required bool empty,
    required Future<int> Function(bool shuffle, String repeatMode) prepare,
  }) async {
    if (empty) return const RejectedEmpty();
    final player = _player;
    final revision = player.admitReplacement();
    onAdmitted?.call(revision);
    final settled = Completer<void>();
    final previous = _replacements;
    _replacements = Future.wait([previous, settled.future]);
    int? prepared;
    try {
      await _pruneBeforePreparing();
      final state = _ref.read(queuePlayerProvider);
      try {
        prepared = await prepare(
          state.shuffle.shuffleOn,
          state.queue.repeatMode.name,
        );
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
          autoPlay: true,
          requestRevision: revision,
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
        outcome: offline
            ? const RejectedUnplayableOffline()
            : const RejectedEmpty(),
      );
    }
    return (target: target, outcome: null);
  }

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
