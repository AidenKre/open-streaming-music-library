/// Rediscovery suggestions: the snapshot pools the repository reads and the
/// pure selection over them. Pure model: no I/O, no clock, no randomness,
/// nothing from `ui/`.
library;

import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/order_text.dart';

/// A Rediscover track's last qualified play is at least this old.
const Duration rediscoverMinAge = Duration(days: 14);

/// The window (ending at captured now) in which an artist counts as recently
/// listened.
const Duration recentArtistWindow = Duration(days: 30);

/// Maximum Rediscover tracks.
const int rediscoverCap = 20;

/// Maximum artists taken into More from your artists.
const int artistCap = 10;

/// Maximum tracks taken per artist.
const int perArtistCap = 2;

/// The two Home suggestion rails, from the top.
enum SuggestionRail { rediscover, moreFromArtists }

/// A resolvable catalog track as the snapshot saw it.
class SuggestionCandidate extends ValueEqual {
  const SuggestionCandidate({
    required this.uuid,
    this.title,
    required this.isDownloaded,
  });

  final String uuid;

  /// The track's current title; null when unknown.
  final String? title;

  /// A usable local download at capture (`usableDownloadPredicate`).
  final bool isDownloaded;

  @override
  List<Object?> get fields => [uuid, title, isDownloaded];

  @override
  String toString() => 'SuggestionCandidate($uuid)';
}

/// A Rediscover pool entry: at least two qualified plays in all time, the
/// last one at least 14 days before the snapshot's captured now.
class RediscoverCandidate {
  const RediscoverCandidate({
    required this.track,
    required this.listeningMicros,
    required this.lastQualifiedAtUtcMs,
  });

  final SuggestionCandidate track;

  /// All-time listening time in integer microseconds (exact ties).
  final int listeningMicros;

  /// Start of the most recent qualified play (UTC ms).
  final int lastQualifiedAtUtcMs;
}

/// A recently listened artist (at least one qualified play in the last 30
/// days) and its catalog tracks with zero qualified plays in all time.
class ArtistPool {
  const ArtistPool({
    required this.artistId,
    required this.recentMicros,
    required this.recentQualifiedPlays,
    required this.candidates,
  });

  final int artistId;

  /// Listening time in the last 30 days, integer microseconds.
  final int recentMicros;

  /// Qualified plays in the last 30 days (>= 1).
  final int recentQualifiedPlays;

  /// Unplayed (zero qualified plays) catalog tracks of the artist, any order.
  final List<SuggestionCandidate> candidates;
}

/// Everything the selection needs, read from one history snapshot.
class SuggestionPools {
  const SuggestionPools({required this.rediscover, required this.artists});

  /// Rediscover candidates, any order.
  final List<RediscoverCandidate> rediscover;

  /// Recently listened artists, any order.
  final List<ArtistPool> artists;

  /// These pools without the tracks [uuids].
  SuggestionPools without(Set<String> uuids) => SuggestionPools(
    rediscover: [
      for (final candidate in rediscover)
        if (!uuids.contains(candidate.track.uuid)) candidate,
    ],
    artists: [
      for (final artist in artists)
        ArtistPool(
          artistId: artist.artistId,
          recentMicros: artist.recentMicros,
          recentQualifiedPlays: artist.recentQualifiedPlays,
          candidates: [
            for (final candidate in artist.candidates)
              if (!uuids.contains(candidate.uuid)) candidate,
          ],
        ),
    ],
  );
}

/// The two rails' contents. An empty list means that rail collapses.
class Suggestions {
  const Suggestions({required this.rediscover, required this.moreFromArtists});

  final List<SuggestionCandidate> rediscover;
  final List<SuggestionCandidate> moreFromArtists;
}

/// Picks both rails from [pools] for the current track [currentUuid] and the
/// Home chip's [filter].
Suggestions selectSuggestions(
  SuggestionPools pools, {
  String? currentUuid,
  required BrowseFilters filter,
}) {
  bool eligible(SuggestionCandidate c) =>
      c.uuid != currentUuid && (!filter.downloaded || c.isDownloaded);

  final rediscover = pools.rediscover.where((c) => eligible(c.track)).toList()
    ..sort((a, b) {
      final byListening = b.listeningMicros.compareTo(a.listeningMicros);
      if (byListening != 0) return byListening;
      final byLast = a.lastQualifiedAtUtcMs.compareTo(b.lastQualifiedAtUtcMs);
      if (byLast != 0) return byLast;
      return a.track.uuid.compareTo(b.track.uuid);
    });

  final rankedArtists = pools.artists.toList()
    ..sort((a, b) {
      final byMicros = b.recentMicros.compareTo(a.recentMicros);
      if (byMicros != 0) return byMicros;
      final byPlays = b.recentQualifiedPlays.compareTo(a.recentQualifiedPlays);
      if (byPlays != 0) return byPlays;
      return a.artistId.compareTo(b.artistId);
    });
  final picks = <List<SuggestionCandidate>>[];
  for (final artist in rankedArtists) {
    final usable = [
      for (final c in artist.candidates.where(eligible)) (c, _titleOrder(c)),
    ];
    if (usable.isEmpty) continue;
    usable.sort(_compareByTitleThenUuid);
    picks.add([for (final (c, _) in usable.take(perArtistCap)) c]);
    if (picks.length == artistCap) break;
  }
  final interleaved = <SuggestionCandidate>[
    for (var round = 0; round < perArtistCap; round++)
      for (final p in picks)
        if (round < p.length) p[round],
  ];

  return Suggestions(
    rediscover: List.unmodifiable(
      rediscover.take(rediscoverCap).map((c) => c.track),
    ),
    moreFromArtists: List.unmodifiable(interleaved),
  );
}

String? _titleOrder(SuggestionCandidate c) => switch (c.title) {
  null => null,
  final title => orderText(title),
};

/// [orderText] of the title ascending (unknown title after every known one),
/// then uuid.
int _compareByTitleThenUuid(
  (SuggestionCandidate, String?) a,
  (SuggestionCandidate, String?) b,
) {
  final (ca, ta) = a;
  final (cb, tb) = b;
  if (ta != tb) {
    if (ta == null) return 1;
    if (tb == null) return -1;
    return ta.compareTo(tb);
  }
  return ca.uuid.compareTo(cb.uuid);
}
