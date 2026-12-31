import 'package:frontend/features/stats/viewmodel/listen_dates.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/today.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

/// What the model is asked for: the rows of a ranking of [kind] read so far,
/// of the snapshot [token], both null before there is one, and what the picker
/// marks in [pickerRange], null while that is closed.
typedef RankingKey = ({
  ItemKind kind,
  List<RankedEntry<Object>>? rows,
  HistorySnapshotToken? token,
  StatsRange? pickerRange,
});

/// One ranked item.
typedef RankedItem = ({
  /// As the library has it now, or had it last.
  LibraryItem item,
  LibraryRow row,
  double seconds,
  int plays,
  bool isGone,
});

/// What the app knows now of what the page shows.
typedef RankingReading = ({
  SyncLine syncLine,
  bool isOffline,
  DateTime today,

  /// Null until the first rows were read.
  List<RankedItem>? items,

  /// Of the whole ranking.
  ListPlay play,

  /// Empty until they were read.
  Set<DateTime> listenDates,
});

/// The one provider the view model watches, so that no change reaches it while
/// its page is not drawn (see `keepWhileOpen`).
final rankingReadingProvider = Provider.autoDispose
    .family<RankingReading, RankingKey>((ref, key) {
      final (:kind, :rows, :token, :pickerRange) = key;
      return (
        syncLine: ref.watch(syncLineProvider),
        isOffline: ref.watch(offlineModeProvider),
        today: ref.watch(todayProvider),
        items: rows == null ? null : _watchItems(ref, kind, rows),
        play: token == null
            ? (canPlay: false, offReason: null)
            : watchPlayOfList(ref, RankingList(kind, token)),
        listenDates: token == null || pickerRange == null
            ? const {}
            : ref
                      .watch(
                        listenDatesProvider((token: token, range: pickerRange)),
                      )
                      .value ??
                  const {},
      );
    });

typedef _Current = ({ItemKind kind, List<RankedEntry<Object>> rows});

final _currentProvider = StreamProvider.autoDispose
    .family<CurrentStatsEntities, _Current>((ref, asked) {
      final entities = [for (final entry in asked.rows) entry.entity];
      return ref
          .watch(listeningStatsRepositoryProvider)
          .watchCurrent(
            trackUuids: [
              for (final track in entities.whereType<TrackUI>()) track.uuidId,
            ],
            artistIds: [
              for (final artist in entities.whereType<ArtistUI>()) artist.id,
            ],
            albumIds: [
              for (final album in entities.whereType<AlbumUI>()) album.id,
            ],
          );
    });

List<RankedItem> _watchItems(
  Ref ref,
  ItemKind kind,
  List<RankedEntry<Object>> rows,
) {
  final current = ref.watch(_currentProvider((kind: kind, rows: rows))).value;
  final found = [
    for (final RankedEntry(:entity, :listeningSeconds, :qualifiedPlays) in rows)
      () {
        // Until the library has been asked, the item is the one just ranked.
        final now = current == null ? entity : current.currentOf(entity);
        return (
          item: _itemOf(now ?? entity),
          seconds: listeningSeconds,
          plays: qualifiedPlays,
          isGone: now == null,
        );
      }(),
  ];
  final rowOf = _watchRowsOf(ref, [for (final it in found) it.item]);
  return [
    for (final (:item, :seconds, :plays, :isGone) in found)
      (
        item: item,
        row: rowOf(item),
        seconds: seconds,
        plays: plays,
        isGone: isGone,
      ),
  ];
}

LibraryItem _itemOf(Object entity) => switch (entity) {
  TrackUI() => TrackItem(entity),
  ArtistUI() => ArtistItem(entity),
  AlbumUI() => AlbumItem(entity),
  _ => throw ArgumentError.value(entity, 'entity'),
};

/// How each of [items] is shown, with what the app knows of it now.
LibraryRow Function(LibraryItem item) _watchRowsOf(
  Ref ref,
  List<LibraryItem> items,
) {
  final tracks = watchTrackMarks(ref, [
    for (final item in items.whereType<TrackItem>()) item.track,
  ]);
  final collections = watchCollectionMarks(ref, [
    for (final item in items)
      if (item is! TrackItem) item,
  ]);
  return (item) => switch (item) {
    TrackItem(:final track) => libraryTrackRowOf(track, tracks[track.uuidId]!),
    ArtistItem(:final artist) => libraryArtistRowOf(
      artist,
      collections[item.id]!,
    ),
    AlbumItem(:final album) => libraryAlbumRowOf(album, collections[item.id]!),
  };
}
