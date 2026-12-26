import 'package:drift/drift.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/table_watch.dart';
import 'package:frontend/services/clock.dart';
import 'package:riverpod/riverpod.dart';

/// Listening statistics: every aggregate of one range
/// read from local history in SQL, bounded by an insertion boundary.
class ListeningStatsRepository {
  /// [downloadedArtOnly] says whether covers must come from usable downloads
  /// only: offline the cards use the downloaded-only cover rule, like
  /// Recently Played (whose Downloaded filter auto-applies offline), so a
  /// cover never needs the network. Tracks are unaffected.
  ///
  /// [offsetAt] is the zone the local ranges are read in, asked at every read:
  /// their days, months and years are never stored.
  ListeningStatsRepository(
    this._db,
    this._browse, {
    bool Function()? downloadedArtOnly,
    ZoneOffsetAt offsetAt = deviceZoneOffset,
  }) : _downloadedArtOnly = downloadedArtOnly ?? (() => false),
       _offsetAt = offsetAt;

  final bool Function() _downloadedArtOnly;

  final ZoneOffsetAt _offsetAt;

  final AppDatabase _db;
  final BrowseRepository _browse;

  /// The statistics of [range] over history rows with `local_id <=`
  /// [boundaryLocalId], at [capturedNowUtcMs].
  ///
  /// Every read runs in one transaction, so totals, chart and lists come
  /// from one snapshot.
  Future<ListeningStats> load(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs,
  ) => _db.transaction(() => _load(range, boundaryLocalId, capturedNowUtcMs));

  /// Counted listens within the boundary still waiting to upload that
  /// started in [range]'s counted window at [capturedNowUtcMs]: the ones the
  /// range's totals include (never a future-dated one).
  Future<int> pendingListens(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs,
  ) async {
    final row = await _db
        .customSelect(
          'SELECT COUNT(*) AS n FROM history_events '
          'WHERE $_baseFilter AND pending_upload = 1 AND $_inRange',
          // ?1..?4 of the shared fragments (?5 is not referenced here).
          variables: _vars(
            range,
            boundaryLocalId,
            capturedNowUtcMs,
          ).sublist(0, 4),
          readsFrom: {_db.historyEvents},
        )
        .getSingle();
    return row.read<int>('n');
  }

  /// Whether any countable listen exists within the insertion boundary,
  /// whatever its date: tells "no history at all" from "none in this range".
  Future<bool> hasListens(int boundaryLocalId) async {
    final row = await _db
        .customSelect(
          'SELECT EXISTS(SELECT 1 FROM history_events '
          'WHERE $_baseFilter) AS present',
          variables: [
            Variable.withInt(boundaryLocalId),
            Variable.withReal(double.maxFinite),
          ],
          readsFrom: {_db.historyEvents},
        )
        .getSingle();
    return row.read<int>('present') == 1;
  }

  /// The UTC calendar years holding at least one counted listen (the
  /// filters of [load], started before [capturedNowUtcMs]) among rows with
  /// `local_id <=` [boundaryLocalId], newest first.
  Future<List<int>> listeningYears(
    int boundaryLocalId,
    int capturedNowUtcMs,
  ) async {
    final rows = await _db
        .customSelect(
          "SELECT DISTINCT CAST(strftime('%Y', occurred_at / 1000, "
          "'unixepoch') AS INTEGER) AS y FROM history_events "
          'WHERE $_baseFilter AND occurred_at < ?3 ORDER BY y DESC',
          variables: [
            Variable.withInt(boundaryLocalId),
            Variable.withReal(double.maxFinite),
            Variable.withInt(capturedNowUtcMs),
          ],
          readsFrom: {_db.historyEvents},
        )
        .get();
    return [for (final r in rows) r.read<int>('y')];
  }

  /// The first dates of the buckets of [range]'s chart that hold a counted
  /// listen: days of a week or month, months of a year, years of all time. The
  /// hours of a day have no date of their own, so theirs is the day's.
  ///
  /// The bounds are those of [load], and it is one read: made in the same
  /// transaction as a [load], it tells of the same listens.
  Future<Set<DateTime>> datesWithListens(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs,
  ) async {
    final window = range.resolve(capturedNowUtcMs, offsetAt: _offsetAt);
    final points = await _secondsByInstant(
      _vars(range, boundaryLocalId, capturedNowUtcMs),
    );
    final plan = window.bucketPlan(
      earliestListenUtcMs: points.firstOrNull?.instant,
    );
    final zone = window.isLocal ? _offsetAt : (int _) => Duration.zero;
    return {
      for (final bucket in _bucketsOf(plan, points))
        if (bucket.listeningSeconds > 0)
          localDateOf(bucket.startUtcMs, offsetAt: zone),
    };
  }

  Future<ListeningStats> _load(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs,
  ) async {
    final window = range.resolve(capturedNowUtcMs, offsetAt: _offsetAt);
    final vars = _vars(range, boundaryLocalId, capturedNowUtcMs);
    final totals = await _totals(vars);
    final firstListenUtcMs = totals.read<int?>('earliest');
    final plan = window.bucketPlan(earliestListenUtcMs: firstListenUtcMs);
    final points = window.isLocal ? await _secondsByInstant(vars) : null;
    final buckets = points == null
        ? await _buckets(window, plan, vars)
        : _bucketsOf(plan, points);
    final activeDays = points == null
        ? totals.read<int>('days')
        : _localDayCount(points);
    final trackRows = await _ranking(vars, _trackKey);
    final artistRows = await _ranking(vars, _artistKey);
    final albumRows = await _ranking(vars, _albumKey);
    final tracks = await _browse.getTracksByUuids([
      for (final r in trackRows) r.read<String>('k'),
    ]);
    final artists = await _browse.getArtistsByIds([
      for (final r in artistRows) r.read<int>('k'),
    ], downloadedArtOnly: _downloadedArtOnly());
    final albums = await _browse.getAlbumsByIds([
      for (final r in albumRows) r.read<int>('k'),
    ], downloadedArtOnly: _downloadedArtOnly());
    return ListeningStats(
      range: range,
      window: window,
      boundaryLocalId: boundaryLocalId,
      totals: ListeningTotals(
        listeningSeconds: totals.read<double>('secs'),
        qualifiedPlays: totals.read<int>('q'),
        uniqueTracks: totals.read<int>('uniq'),
        activeDays: activeDays,
        firstListenUtcMs: firstListenUtcMs,
      ),
      unavailable: ListeningSubtotal(
        listeningSeconds: totals.read<double>('u_secs'),
        qualifiedPlays: totals.read<int>('u_q'),
      ),
      futureTimestampCount: totals.read<int>('future'),
      buckets: buckets,
      chartCapped: plan.capped,
      topTracks: _entries(
        _ranked<TrackUI, String>(trackRows, tracks, (t) => t.uuidId),
      ),
      topArtists: _entries(
        _ranked<ArtistUI, int>(artistRows, artists, (a) => a.id),
      ),
      topAlbums: _entries(
        _ranked<AlbumUI, int>(albumRows, albums, (a) => a.id),
      ),
    );
  }

  /// The positional variables ?1..?5 of the shared fragments.
  List<Variable> _vars(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs,
  ) {
    final window = range.resolve(capturedNowUtcMs, offsetAt: _offsetAt);
    return [
      Variable.withInt(boundaryLocalId),
      Variable.withReal(double.maxFinite),
      Variable.withInt(window.countedEndUtcMs),
      Variable.withInt(window.startUtcMs ?? _minUtcMs),
      Variable.withInt(capturedNowUtcMs),
    ];
  }

  /// The counted listens of a range, one row per quarter hour of UTC,
  /// ascending: every zone offset in use puts local midnights and hours on
  /// quarter-hour boundaries, so no row straddles two days or buckets.
  Future<List<({int instant, double secs})>> _secondsByInstant(
    List<Variable> vars,
  ) async {
    final rows = await _db
        .customSelect(
          'SELECT (occurred_at / $_quarterHourMs) * $_quarterHourMs AS instant, '
          'SUM(seconds_played) AS secs '
          'FROM history_events '
          'WHERE $_baseFilter AND $_inRange '
          'GROUP BY occurred_at / $_quarterHourMs ORDER BY instant',
          variables: vars.sublist(0, 4),
          readsFrom: {_db.historyEvents},
        )
        .get();
    return [
      for (final r in rows)
        (instant: r.read<int>('instant'), secs: r.read<double>('secs')),
    ];
  }

  /// The seconds of [points] in the plan's buckets, which tile the window:
  /// each instant falls in the one bucket that holds it.
  List<ListeningBucket> _bucketsOf(
    StatsBucketPlan plan,
    List<({int instant, double secs})> points,
  ) {
    final spans = plan.spans;
    final sums = List<double>.filled(spans.length, 0.0);
    var i = 0;
    for (final p in points) {
      while (i < spans.length && spans[i].endUtcMs <= p.instant) {
        i++;
      }
      if (i == spans.length) break;
      if (spans[i].startUtcMs <= p.instant) sums[i] += p.secs;
    }
    return [
      for (var j = 0; j < spans.length; j++)
        ListeningBucket(
          startUtcMs: spans[j].startUtcMs,
          endUtcMs: spans[j].endUtcMs,
          listeningSeconds: sums[j],
        ),
    ];
  }

  /// How many local calendar days hold [points], in the device's zone.
  int _localDayCount(List<({int instant, double secs})> points) => {
    for (final p in points) localDateOf(p.instant, offsetAt: _offsetAt),
  }.length;

  /// One row of totals, the unavailable subtotal, the future count and the
  /// earliest counted listen.
  Future<QueryRow> _totals(List<Variable> vars) => _db
      .customSelect(
        'SELECT '
        'COALESCE(SUM(CASE WHEN $_inRange THEN seconds_played END), 0.0) '
        'AS secs, '
        'COUNT(CASE WHEN $_inRange AND $_qualified THEN 1 END) AS q, '
        'COUNT(DISTINCT CASE WHEN $_inRange AND $_qualified '
        'THEN entity_ref END) AS uniq, '
        'COUNT(DISTINCT CASE WHEN $_inRange '
        'THEN occurred_at / ${Duration.millisecondsPerDay} END) AS days, '
        'COALESCE(SUM(CASE WHEN $_inRange AND NOT $_resolvable '
        'THEN seconds_played END), 0.0) AS u_secs, '
        'COUNT(CASE WHEN $_inRange AND $_qualified AND NOT $_resolvable '
        'THEN 1 END) AS u_q, '
        'COUNT(CASE WHEN occurred_at >= ?5 THEN 1 END) AS future, '
        'MIN(CASE WHEN $_inRange THEN occurred_at END) AS earliest '
        'FROM history_events WHERE $_baseFilter',
        variables: vars,
        readsFrom: {_db.historyEvents, _db.tracks, _db.trackmetadata},
      )
      .getSingle();

  /// The zero-filled chart: one grouped sum, then a walk over the plan.
  Future<List<ListeningBucket>> _buckets(
    StatsWindow window,
    StatsBucketPlan plan,
    List<Variable> vars,
  ) async {
    if (plan.spans.isEmpty) return const [];
    final isDay = window.unit == StatsBucketUnit.day;
    final keyExpr = isDay
        ? 'occurred_at / ${Duration.millisecondsPerDay}'
        : "strftime('%Y-%m', occurred_at / 1000, 'unixepoch')";
    final rows = await _db
        .customSelect(
          'SELECT $keyExpr AS k, SUM(seconds_played) AS secs '
          'FROM history_events '
          'WHERE $_baseFilter AND $_inRange AND occurred_at >= ?6 '
          'GROUP BY k',
          variables: [...vars, Variable.withInt(plan.spans.first.startUtcMs)],
          readsFrom: {_db.historyEvents},
        )
        .get();
    final byKey = {
      for (final r in rows) r.data['k'].toString(): r.read<double>('secs'),
    };
    return [
      for (final span in plan.spans)
        ListeningBucket(
          startUtcMs: span.startUtcMs,
          endUtcMs: span.endUtcMs,
          listeningSeconds:
              byKey[isDay
                  ? (span.startUtcMs ~/ Duration.millisecondsPerDay).toString()
                  : _monthKey(span.startUtcMs)] ??
              0.0,
        ),
    ];
  }

  /// Rows `(k, micros, q)` grouped by [keyExpr] (a SQL expression over an
  /// `entity_ref`; NULL = not ranked), ranked by seconds, qualified plays,
  /// then key. Seconds are summed as integer microseconds so equal recorded
  /// time ties exactly whatever the split (double sums differ in the last bit).
  /// With [after] only rows strictly after that keyset position are returned;
  /// a null [limit] returns all of them.
  /// The one ranking definition: the top lists and the paged lists share it.
  /// The plays of a track are added up first, so its key is looked up once: the
  /// inner LIMIT keeps SQLite from putting [keyExpr] wherever `k` stands.
  Future<List<QueryRow>> _ranking(
    List<Variable> vars,
    String keyExpr, {
    RankCursor<Object>? after,
    int? limit = _topLimit,
  }) {
    final keyVar = switch (after?.key) {
      final int k => Variable.withInt(k),
      final String k => Variable.withString(k),
      null => null,
      final k => throw ArgumentError.value(
        k,
        'after.key',
        'must be an int or a String',
      ),
    };
    return _db
        .customSelect(
          'SELECT k, SUM(track_micros) AS micros, SUM(track_plays) AS q '
          'FROM (SELECT $keyExpr AS k, track_micros, track_plays '
          'FROM (SELECT entity_ref, $_listeningMicros AS track_micros, '
          'COUNT(CASE WHEN $_qualified THEN 1 END) AS track_plays '
          'FROM history_events WHERE $_baseFilter AND $_inRange '
          'GROUP BY entity_ref) LIMIT -1) '
          'WHERE k IS NOT NULL GROUP BY k '
          '${after == null ? '' : 'HAVING micros < ?7 OR (micros = ?7 AND '
                    '(q < ?8 OR (q = ?8 AND k > ?9))) '}'
          'ORDER BY micros DESC, q DESC, k ASC LIMIT ?6',
          variables: [
            ...vars,
            // SQLite reads a negative LIMIT as "no limit".
            Variable.withInt(limit ?? -1),
            if (after != null) ...[
              Variable.withInt(after.listeningMicros),
              Variable.withInt(after.qualifiedPlays),
              keyVar!,
            ],
          ],
          readsFrom: {
            _db.historyEvents,
            _db.tracks,
            _db.trackmetadata,
            _db.artists,
            _db.albums,
          },
        )
        .get();
  }

  /// The shown [trackUuids], [artistIds] and [albumIds] as they resolve now
  /// through the by-ID resolvers: emitted on listen and again whenever the
  /// catalog tables change, one read at a time ([watchTables]). Ids that no
  /// longer resolve are absent.
  Stream<CurrentStatsEntities> watchCurrent({
    List<String> trackUuids = const [],
    List<int> artistIds = const [],
    List<int> albumIds = const [],
  }) {
    return watchTables(
      _db,
      [_db.trackmetadata, _db.tracks, _db.albums, _db.artists],
      () async {
        final tracks = trackUuids.isEmpty
            ? const <TrackUI>[]
            : await _browse.getTracksByUuids(trackUuids);
        final artists = artistIds.isEmpty
            ? const <ArtistUI>[]
            : await _browse.getArtistsByIds(
                artistIds,
                downloadedArtOnly: _downloadedArtOnly(),
              );
        final albums = albumIds.isEmpty
            ? const <AlbumUI>[]
            : await _browse.getAlbumsByIds(
                albumIds,
                downloadedArtOnly: _downloadedArtOnly(),
              );
        return CurrentStatsEntities(
          tracks: {for (final t in tracks) t.uuidId: t},
          artists: {for (final a in artists) a.id: a},
          albums: {for (final a in albums) a.id: a},
        );
      },
    );
  }

  /// One keyset page of the track ranking inside [range]'s window, hydrated
  /// (one resolver call) and in rank order. Each entry carries the cursor built
  /// from the row's exact integer microseconds, qualified plays and uuid.
  /// Plain reads: callers run it inside the snapshot service's page
  /// transaction.
  Future<List<RankedPageEntry<TrackUI, String>>> trackRanking(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs, {
    RankCursor<String>? after,
    required int limit,
  }) => _rankingPage<TrackUI, String>(
    range,
    boundaryLocalId,
    capturedNowUtcMs,
    keyExpr: _trackKey,
    after: after,
    limit: limit,
    hydrate: _browse.getTracksByUuids,
    idOf: (t) => t.uuidId,
  );

  /// One keyset page of the artist ranking (current catalog parent ids).
  Future<List<RankedPageEntry<ArtistUI, int>>> artistRanking(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs, {
    RankCursor<int>? after,
    required int limit,
  }) => _rankingPage<ArtistUI, int>(
    range,
    boundaryLocalId,
    capturedNowUtcMs,
    keyExpr: _artistKey,
    after: after,
    limit: limit,
    hydrate: (ids) =>
        _browse.getArtistsByIds(ids, downloadedArtOnly: _downloadedArtOnly()),
    idOf: (a) => a.id,
  );

  /// One keyset page of the album ranking (current catalog parent ids).
  Future<List<RankedPageEntry<AlbumUI, int>>> albumRanking(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs, {
    RankCursor<int>? after,
    required int limit,
  }) => _rankingPage<AlbumUI, int>(
    range,
    boundaryLocalId,
    capturedNowUtcMs,
    keyExpr: _albumKey,
    after: after,
    limit: limit,
    hydrate: (ids) =>
        _browse.getAlbumsByIds(ids, downloadedArtOnly: _downloadedArtOnly()),
    idOf: (a) => a.id,
  );

  /// The uuids of the whole track ranking inside [range]'s window, in rank
  /// order.
  Future<List<String>> rankedTrackUuids(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs,
  ) => _rankedKeys(_vars(range, boundaryLocalId, capturedNowUtcMs), _trackKey);

  /// The ids of the whole artist ranking (current catalog parent ids).
  Future<List<int>> rankedArtistIds(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs,
  ) => _rankedKeys(_vars(range, boundaryLocalId, capturedNowUtcMs), _artistKey);

  /// The ids of the whole album ranking (current catalog parent ids).
  Future<List<int>> rankedAlbumIds(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs,
  ) => _rankedKeys(_vars(range, boundaryLocalId, capturedNowUtcMs), _albumKey);

  Future<List<K>> _rankedKeys<K extends Object>(
    List<Variable> vars,
    String keyExpr,
  ) async => [
    for (final row in await _ranking(vars, keyExpr, limit: null))
      row.read<K>('k'),
  ];

  /// The shared paged-ranking body: the same variables as [_load], the one
  /// ranking query, then hydration and the row-to-entry mapping.
  Future<List<RankedPageEntry<T, K>>> _rankingPage<T, K extends Object>(
    StatsRange range,
    int boundaryLocalId,
    int capturedNowUtcMs, {
    required String keyExpr,
    required RankCursor<K>? after,
    required int limit,
    required Future<List<T>> Function(List<K>) hydrate,
    required K Function(T) idOf,
  }) async {
    final vars = _vars(range, boundaryLocalId, capturedNowUtcMs);
    final rows = await _ranking(vars, keyExpr, after: after, limit: limit);
    final entities = await hydrate([for (final r in rows) r.read<K>('k')]);
    return _ranked<T, K>(rows, entities, idOf);
  }

  List<RankedEntry<T>> _entries<T, K>(List<RankedPageEntry<T, K>> l) => [
    for (final e in l) e.entry,
  ];

  /// Ranked rows joined to their hydrated entities, in rank order; a row
  /// whose entity did not hydrate is skipped.
  List<RankedPageEntry<T, K>> _ranked<T, K extends Object>(
    List<QueryRow> rows,
    List<T> entities,
    K Function(T) idOf,
  ) {
    final byId = {for (final e in entities) idOf(e): e};
    return [
      for (final r in rows)
        if (byId[r.read<K>('k')] case final entity?)
          RankedPageEntry(
            RankedEntry(
              entity: entity,
              listeningSeconds: r.read<int>('micros') / 1e6,
              qualifiedPlays: r.read<int>('q'),
            ),
            RankCursor<K>(
              listeningMicros: r.read<int>('micros'),
              qualifiedPlays: r.read<int>('q'),
              key: r.read<K>('k'),
            ),
          ),
    ];
  }
}

const _topLimit = 10;

/// The most seconds one listen row may carry and still count: seven days of
/// played audio, which no real listen of a single track reaches. Rows above
/// it are excluded from every statistic, which keeps the integer-microsecond
/// ranking sum far from SQLite's 64-bit overflow (it would take more than 15
/// million rows of this length).
const maxListenSeconds = 7 * 24 * 3600.0;

/// The played track's uuid, only when the track still resolves.
const _trackKey = 'CASE WHEN $_resolvable THEN entity_ref END';

/// The played track's current artist, only when its `artists` row exists.
const _artistKey =
    '(SELECT tm.artist_id FROM tracks t '
    'JOIN trackmetadata tm ON tm.uuid_id = t.uuid_id '
    'JOIN artists ar ON ar.id = tm.artist_id WHERE t.uuid_id = entity_ref)';

/// The played track's current album, only when the album and its album
/// artist rows exist (the album projection's join).
const _albumKey =
    '(SELECT tm.album_id FROM tracks t '
    'JOIN trackmetadata tm ON tm.uuid_id = t.uuid_id '
    'JOIN albums al ON al.id = tm.album_id '
    'JOIN artists aa ON aa.id = al.artist_id WHERE t.uuid_id = entity_ref)';

String _monthKey(int utcMs) {
  final d = DateTime.fromMillisecondsSinceEpoch(utcMs, isUtc: true);
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}';
}

// SQL fragments shared by the aggregates. Positional variables: ?1 boundary
// local_id, ?2 double.maxFinite (SQLite stores +Infinity, so "finite" is
// `<= maxFinite`; the fragment itself bounds seconds by [maxListenSeconds],
// ?2 remains for the track-length checks), ?3 counted end, ?4 start (all
// time binds _minUtcMs), ?5 now.

/// Listens within the insertion boundary, whatever their seconds.
const _playRows = '$listenPredicate AND local_id <= ?1';

/// Finalized positive play events of tracks within the insertion boundary,
/// whose seconds are above zero and at most [maxListenSeconds]. The `?2`
/// (finite) check is implied by the bound; it stays so every statement using
/// this fragment keeps referencing ?2 and callers keep binding both variables.
const _baseFilter =
    '$_playRows AND seconds_played > 0 '
    'AND seconds_played <= $maxListenSeconds AND seconds_played <= ?2';

/// Listening time summed as integer microseconds, so equal recorded time
/// ties exactly whatever the split.
const _listeningMicros =
    'SUM(CAST(ROUND(seconds_played * 1000000) AS INTEGER))';

/// The event started inside the range's counted window.
const _inRange = '(occurred_at >= ?4 AND occurred_at < ?3)';

const _quarterHourMs = 15 * Duration.millisecondsPerMinute;

/// DateTime's minimum: stands in for "no start" so ?4 stays a plain bound
/// the `(kind, occurred_at)` index can use.
const _minUtcMs = -8640000000000000;

/// Seconds reach min(30, length / 2); an unknown, non-positive or infinite
/// length requires the full 30 seconds.
const _qualified =
    'seconds_played >= CASE WHEN track_length > 0 AND track_length <= ?2 '
    'THEN MIN(30.0, track_length / 2.0) ELSE 30.0 END';

/// The event's track still resolves (same join as `getTracksByUuids`).
const _resolvable =
    'EXISTS (SELECT 1 FROM tracks t JOIN trackmetadata tm '
    'ON tm.uuid_id = t.uuid_id WHERE t.uuid_id = entity_ref)';

final listeningStatsRepositoryProvider = Provider<ListeningStatsRepository>(
  (ref) => ListeningStatsRepository(
    ref.read(databaseProvider),
    ref.read(browseRepositoryProvider),
    downloadedArtOnly: () => ref.read(offlineModeProvider),
    offsetAt: ref.read(zoneOffsetProvider),
  ),
);

// Public aliases of the fragments above for other history readers (the
// suggestion pools). Positional-variable contract: bind ?1 = boundary
// local_id (Variable.withInt) and ?2 = double.maxFinite (Variable.withReal);
// any further variables of the caller start at ?3.

/// [_baseFilter]: finalized positive play events of tracks within the boundary.
const playRowFilterSql = _baseFilter;

/// [_qualified]: seconds reach min(30, length / 2), else 30.
const qualifiedPlaySql = _qualified;

/// [_listeningMicros]: listening time summed as integer microseconds, the
/// first ranking key of statistics and Home suggestions alike.
const listeningMicrosSql = _listeningMicros;

/// [_resolvable]: the event's track still has `tracks` and `trackmetadata`.
const resolvableTrackSql = _resolvable;

/// [_artistKey]: the played track's current artist id, when its row exists.
const currentArtistKeySql = _artistKey;
