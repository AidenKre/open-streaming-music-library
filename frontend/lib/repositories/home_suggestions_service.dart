/// Home suggestions: one frozen snapshot per rail refresh (a token with
/// catalog attribution + the suggestion pools at its boundary), the pure
/// selection, and hydration. Model: no `ui/` import, no HTTP.
library;

import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/models/suggestions.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/suggestion_pools_repository.dart';
import 'package:riverpod/riverpod.dart';

/// One rail's hydrated picks.
class RailPicks {
  const RailPicks({required this.tracks, required this.emptiedByFilter});

  final List<TrackUI> tracks;

  /// True when [tracks] is empty only because of the Downloaded filter: the
  /// same snapshot and current track give picks without it (the
  /// section says so instead of hiding).
  final bool emptiedByFilter;
}

/// Both rails' picks for one (current track, filter).
class SuggestionView {
  const SuggestionView({
    required this.rediscover,
    required this.moreFromArtists,
    required this.complete,
  });

  final RailPicks rediscover;
  final RailPicks moreFromArtists;

  /// False when some picks are not hydrated yet (they are left out).
  final bool complete;

  RailPicks of(SuggestionRail rail) => switch (rail) {
    SuggestionRail.rediscover => rediscover,
    SuggestionRail.moreFromArtists => moreFromArtists,
  };
}

/// A frozen history snapshot and its pools, with the tracks hydrated so far.
class SuggestionSnapshot {
  SuggestionSnapshot({required this.token, required this.pools})
    : _hydrated = {},
      _missing = {};

  SuggestionSnapshot._reduced(SuggestionSnapshot whole, this.pools)
    : token = whole.token,
      _hydrated = whole._hydrated,
      _missing = whole._missing;

  final HistorySnapshotToken token;
  final SuggestionPools pools;

  final Map<String, TrackUI> _hydrated;

  /// Uuids `getTracksByUuids` dropped: gone from the catalog.
  final Set<String> _missing;

  SuggestionPools get _existing =>
      _missing.isEmpty ? pools : pools.without(_missing);

  /// This snapshot, but it never suggests the tracks [uuids].
  SuggestionSnapshot without(Set<String> uuids) =>
      SuggestionSnapshot._reduced(this, pools.without(uuids));
}

class HomeSuggestionsService {
  HomeSuggestionsService({
    required HistorySnapshotService snapshots,
    required SnapshotFreshness freshness,
    required SuggestionPoolsRepository pools,
    required BrowseRepository browse,
  }) : _snapshots = snapshots,
       _freshness = freshness,
       _pools = pools,
       _browse = browse;

  final HistorySnapshotService _snapshots;
  final SnapshotFreshness _freshness;
  final SuggestionPoolsRepository _pools;
  final BrowseRepository _browse;

  /// The filter key of Home suggestion snapshots.
  static const filterKey = 'home.suggestions';

  Future<SuggestionSnapshot> capture() async {
    final (token, pools) = await _snapshots.captureWith(
      filterKey,
      attribution: true,
      (token) => _pools.load(token.boundaryLocalId, token.capturedNowUtcMs),
    );
    return SuggestionSnapshot(token: token, pools: pools);
  }

  Stream<SnapshotStaleness> watch(SuggestionSnapshot snapshot) =>
      _freshness.watch(snapshot.token, kinds: const {HistoryKind.play});

  SuggestionView pickNow(
    SuggestionSnapshot snapshot, {
    String? currentUuid,
    required BrowseFilters filter,
  }) {
    final picked = selectSuggestions(
      snapshot._existing,
      currentUuid: currentUuid,
      filter: filter,
    );
    final unfiltered = filter.downloaded
        ? selectSuggestions(
            snapshot._existing,
            currentUuid: currentUuid,
            filter: filter.userSetDownloaded(false),
          )
        : picked;
    var complete = true;
    RailPicks rail(
      List<SuggestionCandidate> picks,
      List<SuggestionCandidate> withoutFilter,
    ) {
      final tracks = <TrackUI>[];
      for (final c in picks) {
        final t = snapshot._hydrated[c.uuid];
        if (t == null) {
          complete = false;
        } else {
          tracks.add(t);
        }
      }
      return RailPicks(
        tracks: tracks,
        emptiedByFilter:
            picks.isEmpty && filter.downloaded && withoutFilter.isNotEmpty,
      );
    }

    return SuggestionView(
      rediscover: rail(picked.rediscover, unfiltered.rediscover),
      moreFromArtists: rail(picked.moreFromArtists, unfiltered.moreFromArtists),
      complete: complete,
    );
  }

  Future<SuggestionView> resolve(
    SuggestionSnapshot snapshot, {
    String? currentUuid,
    required BrowseFilters filter,
  }) async {
    // Tracks that turn out to be gone make room for the next ones.
    while (true) {
      final picked = selectSuggestions(
        snapshot._existing,
        currentUuid: currentUuid,
        filter: filter,
      );
      final need = {
        for (final c in [...picked.rediscover, ...picked.moreFromArtists])
          if (!snapshot._hydrated.containsKey(c.uuid)) c.uuid,
      };
      if (need.isEmpty) break;
      for (final track in await _browse.getTracksByUuids([...need])) {
        snapshot._hydrated[track.uuidId] = track;
      }
      final gone = need.difference(snapshot._hydrated.keys.toSet());
      if (gone.isEmpty) break;
      snapshot._missing.addAll(gone);
    }
    return pickNow(snapshot, currentUuid: currentUuid, filter: filter);
  }
}

final homeSuggestionsServiceProvider = Provider<HomeSuggestionsService>(
  (ref) => HomeSuggestionsService(
    snapshots: ref.read(historySnapshotServiceProvider),
    freshness: ref.read(snapshotFreshnessProvider),
    pools: ref.read(suggestionPoolsRepositoryProvider),
    browse: ref.read(browseRepositoryProvider),
  ),
);
