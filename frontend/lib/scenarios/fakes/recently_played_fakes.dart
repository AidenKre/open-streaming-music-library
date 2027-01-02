import 'dart:math' as math;

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/clock.dart';

/// It is Wednesday 17 June 2026, 18:04 on the device, in whatever zone that is.
final _now = DateTime(2026, 6, 17, 18, 4);

/// How many minutes ago each of the last tracks was played. One before these
/// was played a day earlier than the next.
const _minutesAgo = [0, 5, 9, 12, 16, 21, 26, 29];

const _playsOfArtists = [9, 6, 5, 4, 3, 1];

/// What was played of the sample library, as the approved page has it: the
/// track that plays, then the others of the sample in its order.
///
/// A snapshot never expires, and nothing is played while a run goes on.
class ScenarioRecents implements RecentsSnapshotPager {
  ScenarioRecents(this._items);

  final ScenarioItems _items;

  List<Override> get overrides => [
    recentsSnapshotPagerProvider.overrideWithValue(this),
    clockProvider.overrideWithValue(const _StoppedClock()),
  ];

  /// Everything of [kind] that was played, the last played first.
  List<ResolvedRecent> _playedIn(MediaKind kind, List<TrackUI> library) {
    final playing = sampleLibrary.playing;
    return switch (kind) {
      .artists => [
        for (final (index, artist) in sampleLibrary.artists.indexed)
          _recentOf(.artist, '${artist.id}', artist, index),
      ],
      .albums => [
        for (final (index, album) in [
          sampleLibrary.albums.first,
          ...sampleLibrary.albums.skip(1).toList().reversed,
        ].indexed)
          _recentOf(.album, '${album.id}', album, index),
      ],
      .singles => [
        for (final (index, track)
            in library.where((track) => track.albumId == null).indexed)
          _recentOf(.track, track.uuidId, track, index),
      ],
      .tracks => [
        for (final (index, track) in [
          ...library.where((track) => track.uuidId == playing.uuidId),
          ...library.where((track) => track.uuidId != playing.uuidId),
        ].indexed)
          _recentOf(.track, track.uuidId, track, index),
      ],
    };
  }

  ResolvedRecent _recentOf(ItemKind type, String id, Object item, int index) {
    final last = _minutesAgo.length - 1;
    final playedAt = _now
        .subtract(Duration(minutes: _minutesAgo[math.min(index, last)]))
        .subtract(Duration(days: math.max(0, index - last)));
    return ResolvedRecent(
      ref: RecentRef(
        type: type,
        ref: id,
        occurredAt: playedAt.millisecondsSinceEpoch,
        eventUuid: 'played-$index',
      ),
      entity: item,
      plays: item is ArtistUI ? _playsOfArtists[index] : null,
    );
  }

  static bool _isOnDevice(Object item, List<TrackUI> library) => library.any(
    (track) =>
        track.isDownloaded &&
        switch (item) {
          ArtistUI(:final id) => track.artistId == id,
          AlbumUI(:final id) => track.albumId == id,
          TrackUI(:final uuidId) => track.uuidId == uuidId,
          _ => false,
        },
  );

  Stream<List<ResolvedRecent>> _watch(HistorySnapshotToken token) {
    final (:downloadedOnly, :kind) = token.filterKey as RecentsFilterKey;
    return _items.watchLibrary().map(
      (library) => [
        for (final recent in _playedIn(kind!, library))
          if (!downloadedOnly || _isOnDevice(recent.entity, library)) recent,
      ],
    );
  }

  @override
  Future<HistorySnapshotToken> capture({
    required bool downloadedOnly,
    MediaKind? kind,
  }) async => HistorySnapshotToken(
    boundaryLocalId: 1,
    historyContentVersion: 0,
    capturedNowUtcMs: _now.millisecondsSinceEpoch,
    filterKey: (downloadedOnly: downloadedOnly, kind: kind),
  );

  @override
  Future<SnapshotPageResult<ResolvedRecent, RecentRef>> page(
    HistorySnapshotToken token,
    RecentRef? after,
    int limit, {
    bool withPlays = false,
  }) async {
    final all = await _watch(token).first;
    final rest = after == null
        ? all
        : all.skip(all.indexWhere((recent) => recent.ref == after) + 1);
    final page = rest.take(limit).toList();
    return SnapshotPage(page, rest.length > limit ? page.last.ref : null);
  }

  @override
  Stream<WatchedRows<ResolvedRecent>> watchLoaded(
    HistorySnapshotToken token,
    List<RecentRef> Function() refs, {
    bool withPlays = false,
  }) => _watch(token).map((all) {
    final asked = refs();
    return (
      asked: asked.length,
      rows: [
        for (final recent in all)
          if (asked.contains(recent.ref)) recent,
      ],
    );
  });

  @override
  Stream<SnapshotStaleness> watchFreshness(HistorySnapshotToken token) =>
      const Stream.empty();

  @override
  bool downloadedOnly(HistorySnapshotToken token) =>
      (token.filterKey as RecentsFilterKey).downloadedOnly;

  @override
  Future<List<RecentRef>> allRefs(HistorySnapshotToken token) async => [
    for (final recent in await _watch(token).first) recent.ref,
  ];
}

/// A clock that stands still, so that the times on a page are the same each
/// time.
class _StoppedClock implements Clock {
  const _StoppedClock();

  @override
  int nowUtcMs() => _now.millisecondsSinceEpoch;

  @override
  MonotonicStopwatch stopwatch() => const _StoppedStopwatch();
}

class _StoppedStopwatch implements MonotonicStopwatch {
  const _StoppedStopwatch();

  @override
  Duration get elapsed => .zero;
}
