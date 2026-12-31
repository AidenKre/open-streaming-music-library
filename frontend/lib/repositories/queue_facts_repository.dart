import 'dart:convert' show jsonEncode;
import 'dart:math' show max, min;

import 'package:drift/drift.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/repositories/table_watch.dart';
import 'package:riverpod/riverpod.dart';

/// How many tracks there are and how long they take: null when the length of
/// one is unknown.
typedef QueuedGroup = ({int count, double? seconds});

/// The tracks after an entry of a queue: those added by hand and those of its
/// source, each null when there are none.
typedef TracksToCome = ({QueuedGroup? added, QueuedGroup? source});

/// Which rows of a queue to read: from [before] places before the first of
/// [anchors] that is still in it to [after] places after that. A negative
/// [before] begins behind the anchor.
typedef StretchSpan = ({List<int> anchors, int before, int after});

/// The rows of a queue at the places from [start] to before [end], of [total].
/// [places] has the place of each anchor that is in the queue, by its id.
typedef QueueStretch = ({
  Map<int, int> places,
  List<QueueTrackEntry> entries,
  int start,
  int end,
  int total,
});

/// What the lists and the player show of a stored queue. Every read is live.
class QueueFactsRepository {
  QueueFactsRepository(
    this._db,
    this._queue, {
    Duration quietTime = burstQuietTime,
  }) : _quietTime = quietTime;

  final AppDatabase _db;
  final QueueRepository _queue;

  /// The least time between two counts of what is to come.
  final Duration _quietTime;

  Set<TableInfo<Table, Object?>> get _entryTables => {
    _db.queueSessionPlayOrder,
    _db.queueSessionItems,
    _db.trackmetadata,
    _db.tracks,
  };

  /// Null while [itemId] is not in the queue. Each read goes through the rest
  /// of the queue, so it is not repeated for every page that a sync writes.
  Stream<TracksToCome?> watchTracksToCome(int sessionId, int itemId) =>
      watchTables(
        _db,
        {_db.queueSessionPlayOrder, _db.queueSessionItems, _db.trackmetadata},
        () => _tracksToCome(sessionId, itemId),
        quietTime: _quietTime,
      ).distinct();

  Future<TracksToCome?> _tracksToCome(int sessionId, int itemId) async {
    // One row without a type when nothing comes after the entry, and none
    // without the entry.
    final rows = await _db
        .customSelect(
          'SELECT qsi.queue_type, COUNT(po.item_id) AS tracks, '
          'COUNT(tm.duration) AS timed, SUM(tm.duration) AS seconds '
          'FROM queue_session_play_order AS shown '
          'LEFT JOIN queue_session_play_order AS po '
          'ON po.session_id = shown.session_id '
          'AND po.play_position > shown.play_position '
          'LEFT JOIN queue_session_items AS qsi ON qsi.item_id = po.item_id '
          'LEFT JOIN trackmetadata AS tm ON tm.uuid_id = qsi.uuid_id '
          'WHERE shown.session_id = ? AND shown.item_id = ? '
          'GROUP BY qsi.queue_type',
          variables: [Variable.withInt(sessionId), Variable.withInt(itemId)],
        )
        .get();
    if (rows.isEmpty) return null;
    final groups = {
      for (final row in rows)
        row.readNullable<String>('queue_type'): _groupOf(row),
    };
    return (
      added: groups[QueueItemTypes.manual],
      source: groups[QueueItemTypes.main],
    );
  }

  static QueuedGroup _groupOf(QueryRow row) {
    final count = row.read<int>('tracks');
    return (
      count: count,
      seconds: row.read<int>('timed') == count
          ? row.readNullable<double>('seconds')
          : null,
    );
  }

  /// Null while there is no such queue.
  Stream<QueueOrigin?> watchOrigin(int sessionId) => watchTables(_db, {
    _db.albums,
    _db.artists,
  }, () => _origin(sessionId)).distinct();

  /// The origin of the queue that the next start goes back to; null when
  /// there is none, or none of its tracks is left.
  Stream<QueueOrigin?> watchSavedOrigin() => watchTables(
    _db,
    {_db.queueSessions, _db.queueSessionItems, _db.albums, _db.artists},
    () async {
      final saved = await _queue.getActiveSessionSnapshot();
      return saved?.currentItem == null ? null : _origin(saved!.session.id);
    },
  ).distinct();

  Future<QueueOrigin?> _origin(int sessionId) async {
    final session = await (_db.select(
      _db.queueSessions,
    )..where((s) => s.id.equals(sessionId))).getSingleOrNull();
    if (session == null) return null;
    if (session.sourceAlbumId case final id?) {
      final albums = await _db.getAlbumsByIds([id]);
      if (albums.isNotEmpty) return AlbumOrigin(.fromQueryRow(albums.first));
    } else if (session.sourceArtistId case final id?) {
      final artists = await _db.getArtistsByIds([id]);
      if (artists.isNotEmpty) return ArtistOrigin(.fromQueryRow(artists.first));
    }
    return const LibraryOrigin();
  }

  /// Whether the user added [itemId] to the queue by hand, so that it is not of
  /// the source. Null while it is not in the queue.
  Stream<bool?> watchAddedByHand(int sessionId, int itemId) =>
      watchTables(_db, {_db.queueSessionItems}, () async {
        final item =
            await (_db.select(_db.queueSessionItems)..where(
                  (i) =>
                      i.sessionId.equals(sessionId) & i.itemId.equals(itemId),
                ))
                .getSingleOrNull();
        return item == null ? null : item.queueType == QueueItemTypes.manual;
      }).distinct();

  /// The track that Next plays when [itemId] is the current entry; null when
  /// nothing follows. With [playsOffline] it is the next download that passes.
  Stream<TrackUI?> watchNextTrack(
    int sessionId,
    int itemId, {
    required QueueRepeatMode repeat,
    bool Function(TrackUI track)? playsOffline,
  }) => watchTables(_db, _entryTables, () async {
    final shown = await _queue.getTrackForItem(sessionId, itemId);
    if (shown == null || repeat == QueueRepeatMode.one) return shown?.track;
    Future<TrackUI?> firstFrom(int place) =>
        _firstFrom(sessionId, place, playsOffline: playsOffline);
    final next = await firstFrom(shown.playPosition + 1);
    return next == null && repeat.wrapsAround ? firstFrom(0) : next;
  });

  /// The first track from [place] on, or the first download there that
  /// [playsOffline]. Downloads are read a few at a time: nearly always the
  /// first one plays.
  Future<TrackUI?> _firstFrom(
    int sessionId,
    int place, {
    required bool Function(TrackUI track)? playsOffline,
  }) async {
    const atOnce = 20;
    for (var from = place; ;) {
      final rows = await _db
          .customSelect(
            'SELECT po.play_position, $trackSelectColumns '
            'FROM queue_session_play_order AS po '
            'INNER JOIN queue_session_items AS qsi ON po.item_id = qsi.item_id '
            'INNER JOIN trackmetadata AS tm ON qsi.uuid_id = tm.uuid_id '
            'INNER JOIN tracks AS t ON qsi.uuid_id = t.uuid_id '
            'WHERE po.session_id = ? AND po.play_position >= ? '
            '${playsOffline == null ? '' : 'AND $usableDownloadPredicate '}'
            'ORDER BY po.play_position LIMIT ?',
            variables: [
              Variable.withInt(sessionId),
              Variable.withInt(from),
              Variable.withInt(playsOffline == null ? 1 : atOnce),
            ],
          )
          .get();
      for (final row in rows) {
        final track = TrackUI.fromQueryRow(row);
        if (playsOffline == null || playsOffline(track)) return track;
      }
      if (rows.length < atOnce) return null;
      from = rows.last.read<int>('play_position') + 1;
    }
  }

  /// The rows that [span] asks for at the time of each read; null while none of
  /// its anchors is in the queue.
  Stream<QueueStretch?> watchStretch(
    int sessionId,
    StretchSpan Function() span,
  ) => watchTables(_db, _entryTables, () => _stretch(sessionId, span()));

  Future<QueueStretch?> _stretch(int sessionId, StretchSpan span) async {
    final found = await _db
        .customSelect(
          'SELECT po.item_id, po.play_position, '
          '(SELECT MAX(play_position) + 1 FROM queue_session_play_order '
          'WHERE session_id = ?) AS total '
          'FROM json_each(?) AS anchor '
          'INNER JOIN queue_session_play_order AS po '
          'ON po.session_id = ? AND po.item_id = anchor.value '
          'ORDER BY anchor.key',
          variables: [
            Variable.withInt(sessionId),
            Variable.withString(jsonEncode(span.anchors)),
            Variable.withInt(sessionId),
          ],
        )
        .get();
    if (found.isEmpty) return null;
    final place = found.first.read<int>('play_position');
    final total = found.first.read<int>('total');
    final start = max(0, place - span.before);
    final end = min(total, place + span.after + 1);
    return (
      places: {
        for (final row in found)
          row.read<int>('item_id'): row.read<int>('play_position'),
      },
      entries: await _queue.getSessionTracksPage(
        sessionId,
        startPlayPosition: start,
        limit: end - start,
      ),
      start: start,
      end: end,
      total: total,
    );
  }
}

final queueFactsRepositoryProvider = Provider<QueueFactsRepository>(
  (ref) => QueueFactsRepository(
    ref.watch(databaseProvider),
    ref.watch(queueRepositoryProvider),
  ),
);
