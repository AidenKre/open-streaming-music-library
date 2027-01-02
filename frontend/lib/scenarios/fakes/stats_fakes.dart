import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';
import 'package:frontend/scenarios/fakes/downloads_fakes.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/fakes/settings_fakes.dart' show ScenarioSync;
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/listening_stats_service.dart';
import 'package:frontend/services/ranking_service.dart';
import 'package:frontend/services/today.dart';

/// Made-up listening since 14 March 2024, read on Thursday 3 December 2026 at
/// 10:30. Every day, week, month and year has the numbers of the approved
/// drawing of one, up to that time.
class ScenarioStats {
  ScenarioStats({
    this.isOffline = false,
    this.hasListens = true,
    this.pendingListens = 0,
    this.fails = false,
    this.failsMore = false,
  });

  final bool isOffline;
  final bool hasListens;

  /// The listens of this device that the server does not have yet.
  final int pendingListens;

  /// Whether the numbers cannot be read from here on.
  bool fails;

  /// Whether the later rows of a ranking cannot be read from here on.
  bool failsMore;

  /// The library sync, at rest until the scenario moves it.
  late final sync = ScenarioSync(pendingListens: pendingListens);

  static final _now = DateTime.utc(2026, 12, 3, 10, 30);
  static final _firstListen = DateTime.utc(2024, 3, 14, 9);

  List<Override> get overrides {
    if (isOffline) sync.goOffline();
    return [
      ...sync.overrides,
      clockProvider.overrideWithValue(const _StandingClock()),
      zoneOffsetProvider.overrideWithValue((_) => Duration.zero),
      // Without a timer for the next midnight.
      todayProvider.overrideWithValue(DateTime.utc(2026, 12, 3)),
      listeningStatsServiceProvider.overrideWithValue(_Service(this)),
      listeningStatsRepositoryProvider.overrideWithValue(_Repository()),
      historyRunnerProvider.overrideWith(
        (_) => SingleFlightRunner(
          name: 'history',
          pass: (_) async => const PassDone(),
          backoff: BackoffSchedule(),
        ),
      ),
      lastSyncsProvider.overrideWithBuild(
        (_, _) => LastSyncs(endedAt: {SyncJob.history: _now}),
      ),
      streamsUnavailableNowProvider.overrideWithValue(isOffline),
      libraryActionsProvider.overrideWith(
        (_) => ScenarioLibraryActions(ScenarioItems()),
      ),
    ];
  }

  /// Those of [overrides], and what the rows of a ranking read besides them.
  List<Override> get rankingOverrides => [
    ...overrides,
    rankingServiceProvider.overrideWithValue(_Rankings(this)),
    downloadManagerProvider.overrideWithValue(ScenarioDownloads()),
    currentTrackProvider.overrideWithValue(null),
    conversionJobsProvider.overrideWithBuild((_, _) => const []),
    canPlayListProvider.overrideWith((ref, _) => !isOffline),
    playbackAvailabilityProvider.overrideWith(
      (ref, _) =>
          PlaybackAvailability.of(offline: isOffline, downloaded: 0, total: 1),
    ),
    albumDownloadCountsProvider.overrideWith(
      (ref, _) => const AsyncData((downloaded: 0, total: 1)),
    ),
    artistDownloadCountsProvider.overrideWith(
      (ref, _) => const AsyncData((downloaded: 0, total: 1)),
    ),
  ];

  ListeningStats _statsOf(StatsRange range) {
    final now = _now.millisecondsSinceEpoch;
    final window = range.resolve(now, offsetAt: (_) => Duration.zero);
    final buckets = [
      for (final span in window.bucketPlan(earliestListenUtcMs: _first).spans)
        ListeningBucket(
          startUtcMs: span.startUtcMs,
          endUtcMs: span.endUtcMs,
          listeningSeconds: hasListens && span.startUtcMs < now
              ? 60 * _minutesFrom(window.unit, _dateOf(span.startUtcMs))
              : 0,
        ),
    ];
    final seconds = buckets.fold(0.0, (sum, it) => sum + it.listeningSeconds);
    final active = buckets.where((it) => it.listeningSeconds > 0).length;
    final plays = seconds ~/ 234;
    return ListeningStats(
      range: range,
      window: window,
      boundaryLocalId: 1,
      totals: ListeningTotals(
        listeningSeconds: seconds,
        qualifiedPlays: plays,
        uniqueTracks: plays < 214 ? plays : 214,
        activeDays: switch (window.unit) {
          StatsBucketUnit.hour => active == 0 ? 0 : 1,
          StatsBucketUnit.day => active,
          StatsBucketUnit.month => active * 25,
          StatsBucketUnit.year => active * 204,
        },
        firstListenUtcMs: _first,
      ),
      unavailable: const ListeningSubtotal(
        listeningSeconds: 0,
        qualifiedPlays: 0,
      ),
      futureTimestampCount: 0,
      buckets: buckets,
      chartCapped: false,
      topTracks: _ranked([
        for (final title in const ['Salt Line', 'Night Drive', 'Velvet Notes'])
          sampleLibrary.tracks.firstWhere((track) => track.title == title),
      ]),
      topArtists: _ranked(sampleLibrary.artists),
      topAlbums: _ranked(sampleLibrary.albums),
    );
  }

  int? get _first => hasListens ? _firstListen.millisecondsSinceEpoch : null;

  List<RankedEntry<T>> _ranked<T>(List<T> items) => [
    if (hasListens)
      for (final (index, item) in items.take(3).indexed)
        RankedEntry(
          entity: item,
          listeningSeconds: 3600.0 - 600 * index,
          qualifiedPlays: 14 - 4 * index,
        ),
  ];
}

DateTime _dateOf(int utcMs) =>
    DateTime.fromMillisecondsSinceEpoch(utcMs, isUtc: true);

const _byHour = <double>[
  ...[0, 0, 0, 0, 0, 0, 0, 12, 18, 6, 0, 0],
  ...[24, 9, 0, 0, 0, 7, 21, 15, 11, 0, 0, 0],
];
const _byWeekday = <double>[64, 38, 52, 71, 29, 88, 41];
const _hoursByMonth = [18, 22, 31, 27, 24, 35, 29, 33, 26, 30, 38, 21];
const _hoursByYear = {2024: 140, 2025: 334, 2026: 296};

double _minutesFrom(StatsBucketUnit unit, DateTime start) => switch (unit) {
  StatsBucketUnit.hour => _byHour[start.hour],
  StatsBucketUnit.day => _byWeekday[start.weekday - 1],
  StatsBucketUnit.month => 60.0 * _hoursByMonth[start.month - 1],
  StatsBucketUnit.year => 60.0 * _hoursByYear[start.year]!,
};

class _StandingClock implements Clock {
  const _StandingClock();

  @override
  int nowUtcMs() => ScenarioStats._now.millisecondsSinceEpoch;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Service implements ListeningStatsService {
  _Service(this._scenario);

  final ScenarioStats _scenario;

  @override
  Future<StatsSnapshot> snapshot(StatsRange range) async {
    if (_scenario.fails) throw StateError('The numbers cannot be read.');
    return StatsSnapshot(
      token: HistorySnapshotToken(
        boundaryLocalId: 1,
        historyContentVersion: 1,
        capturedNowUtcMs: ScenarioStats._now.millisecondsSinceEpoch,
        filterKey: range,
      ),
      stats: _scenario._statsOf(range),
      hasHistory: _scenario.hasListens,
      pendingListens: _scenario.pendingListens,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Of the items on the page none has left the library.
class _Repository implements ListeningStatsRepository {
  @override
  Stream<CurrentStatsEntities> watchCurrent({
    List<String> trackUuids = const [],
    List<int> artistIds = const [],
    List<int> albumIds = const [],
  }) => Stream.value(
    CurrentStatsEntities(
      tracks: {
        for (final track in sampleLibrary.tracks)
          if (trackUuids.contains(track.uuidId)) track.uuidId: track,
      },
      artists: {
        for (final artist in sampleLibrary.artists)
          if (artistIds.contains(artist.id)) artist.id: artist,
      },
      albums: {
        for (final album in sampleLibrary.albums)
          if (albumIds.contains(album.id)) album.id: album,
      },
    ),
  );

  @override
  Future<Set<DateTime>> datesWithListens(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs,
  ) async => {
    for (final span
        in range
            .resolve(capturedNowUtcMs, offsetAt: (_) => Duration.zero)
            .bucketPlan(
              earliestListenUtcMs:
                  ScenarioStats._firstListen.millisecondsSinceEpoch,
            )
            .spans)
      if (span.startUtcMs < capturedNowUtcMs) _dateOf(span.startUtcMs),
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The rankings of the sample library, the same for every period: 84 tracks
/// and all artists and albums, each listened to less than the one before.
class _Rankings implements RankingService {
  _Rankings(this._scenario);

  final ScenarioStats _scenario;

  static const _trackCount = 84;

  @override
  Future<(HistorySnapshotToken, RankingRows, int)> first(
    ItemKind kind,
    StatsRange range,
    int limit,
  ) async {
    if (_scenario.fails) throw StateError('The ranking cannot be read.');
    final token = HistorySnapshotToken(
      boundaryLocalId: 1,
      historyContentVersion: 1,
      catalogAttributionVersion: 1,
      capturedNowUtcMs: ScenarioStats._now.millisecondsSinceEpoch,
      filterKey: range,
    );
    return (token, _rows(kind, 0, limit), _itemsOf(kind).length);
  }

  @override
  Future<RankingRows> page(
    ItemKind kind,
    HistorySnapshotToken token,
    Object? after,
    int limit,
  ) async {
    if (_scenario.failsMore) throw StateError('The rows cannot be read.');
    return _rows(kind, after! as int, limit);
  }

  RankingRows _rows(ItemKind kind, int from, int limit) {
    final items = _itemsOf(kind);
    final end = from + limit;
    return SnapshotPage([
      for (var index = from; index < end && index < items.length; index++)
        RankedEntry(
          entity: items[index],
          listeningSeconds: 36000 / (index + 1),
          qualifiedPlays: items.length - index,
        ),
    ], end < items.length ? end : null);
  }

  List<Object> _itemsOf(ItemKind kind) => !_scenario.hasListens
      ? const []
      : switch (kind) {
          ItemKind.track => sampleLibrary.tracks.take(_trackCount).toList(),
          ItemKind.artist => sampleLibrary.artists,
          ItemKind.album => sampleLibrary.albums,
        };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
