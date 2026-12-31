import 'package:frontend/features/stats/viewmodel/stats_state.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/listening_stats_service.dart';
import 'package:frontend/services/today.dart';
import 'package:riverpod/riverpod.dart';

/// What the page shows: the numbers of [snapshot], null while there are none,
/// and in its picker the parts of [pickerRange], null while that is closed.
typedef StatsPageKey = ({StatsSnapshot? snapshot, StatsRange? pickerRange});

/// An item of a top list.
typedef StatsItem = ({
  /// As the library has it now, or had it last.
  LibraryItem item,
  double seconds,
  int plays,
  bool isGone,
  bool canTap,
});

/// What the app knows now of what the page shows.
typedef StatsReading = ({
  SyncLine syncLine,
  bool isOffline,

  /// Null while unknown.
  HistoryDiagnostics? diagnostics,

  /// When the history last synced well; null when it never did, and while that
  /// is not known.
  DateTime? historySyncedAt,
  DateTime today,
  StatsSnapshot? snapshot,

  /// Those of the top lists, in their order.
  Map<ItemKind, List<StatsItem>> items,

  /// The first days of the parts of the picker's range that hold a listen.
  /// Empty until they were read.
  Set<DateTime> listenDates,
});

extension HistoryOfReading on StatsReading {
  /// Whether the server may have listens that no sync has brought here yet.
  bool get canHistoryBeMissing =>
      historySyncedAt == null &&
      !(diagnostics?.waitingForServerSupport ?? false);
}

/// The one provider the view model watches, so that no change reaches it while
/// its page is not drawn (see `keepWhileOpen`).
final statsReadingProvider = Provider.autoDispose
    .family<StatsReading, StatsPageKey>((ref, page) {
      final (:snapshot, :pickerRange) = page;
      return (
        syncLine: ref.watch(syncLineProvider),
        isOffline: ref.watch(offlineModeProvider),
        diagnostics: ref.watch(historyDiagnosticsProvider).value,
        historySyncedAt: ref
            .watch(lastSyncsProvider)
            .value
            ?.endedAt[SyncJob.history],
        today: ref.watch(todayProvider),
        snapshot: snapshot,
        items: snapshot == null ? const {} : _watchItems(ref, snapshot),
        listenDates: snapshot == null || pickerRange == null
            ? const {}
            : ref
                      .watch(
                        _listenDatesProvider((
                          snapshot: snapshot,
                          range: pickerRange,
                        )),
                      )
                      .value ??
                  const {},
      );
    });

Map<ItemKind, List<StatsItem>> _watchItems(Ref ref, StatsSnapshot snapshot) {
  final stats = snapshot.stats;
  final current = ref.watch(_currentItemsProvider(snapshot)).value;
  final codecs = ref.watch(codecSupportProvider);
  final offline = ref.watch(streamsUnavailableNowProvider);

  List<StatsItem> itemsOf<T extends Object>(
    List<RankedEntry<T>> entries,
    LibraryItem Function(T entity) itemOf, {
    bool Function(T entity)? canPlay,
  }) => [
    for (final RankedEntry<T>(:entity, :listeningSeconds, :qualifiedPlays)
        in _shown(entries))
      () {
        // Until the library has been asked, the item is the one just ranked.
        final now = current == null ? entity : current.currentOf(entity) as T?;
        return (
          item: itemOf(now ?? entity),
          seconds: listeningSeconds,
          plays: qualifiedPlays,
          isGone: now == null,
          canTap: now != null && (canPlay?.call(now) ?? true),
        );
      }(),
  ];

  return {
    ItemKind.artist: itemsOf(stats.topArtists, ArtistItem.new),
    ItemKind.album: itemsOf(stats.topAlbums, AlbumItem.new),
    ItemKind.track: itemsOf(
      stats.topTracks,
      TrackItem.new,
      canPlay: (TrackUI track) =>
          codecs.availabilityOf([track], offline: offline).canPlay,
    ),
  };
}

Iterable<RankedEntry<T>> _shown<T>(List<RankedEntry<T>> entries) =>
    entries.take(StatsTopList.length);

final _currentItemsProvider = StreamProvider.autoDispose
    .family<CurrentStatsEntities, StatsSnapshot>((ref, snapshot) {
      final stats = snapshot.stats;
      return ref
          .watch(listeningStatsRepositoryProvider)
          .watchCurrent(
            trackUuids: [
              for (final entry in _shown(stats.topTracks)) entry.entity.uuidId,
            ],
            artistIds: [
              for (final entry in _shown(stats.topArtists)) entry.entity.id,
            ],
            albumIds: [
              for (final entry in _shown(stats.topAlbums)) entry.entity.id,
            ],
          );
    });

/// Of the same listens as the numbers of the snapshot.
final _listenDatesProvider = FutureProvider.autoDispose
    .family<Set<DateTime>, ({StatsSnapshot snapshot, StatsRange range})>(
      (ref, asked) => ref
          .watch(listeningStatsRepositoryProvider)
          .datesWithListens(
            asked.range,
            asked.snapshot.token.boundaryLocalId,
            asked.snapshot.token.capturedNowUtcMs,
          ),
    );
