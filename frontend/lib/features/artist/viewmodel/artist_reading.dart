import 'package:frontend/features/artist/viewmodel/artist_state.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

/// A full list in its order.
typedef OrderedSection = ({ArtistSection section, LibrarySort sort});

/// A page of [artist] with the full list [open], or null for the overview.
typedef ArtistPageKey = ({ArtistScope artist, OrderedSection? open});

/// The list of a section and what the page has read of it.
typedef SectionReading = ({ListQuery query, PagedRows<LibraryItem> rows});

/// What the app knows now of an artist and of what their page shows.
typedef ArtistReading = ({
  String tabName,
  SyncLine syncLine,
  bool isOffline,

  /// Whether people use touch here, where nothing can hover over a row.
  bool alwaysShowsRowMenu,
  AsyncValue<ArtistUI?> artist,

  /// Whether the artist was looked up and the library does not have them.
  bool isGone,
  ArtistFacts? facts,
  bool canPlay,
  String? playOffReason,
  bool isPlaybackOn,

  /// Null for the overview.
  OrderedSection? open,

  /// The lists that are shown: every one on the overview, each with no more
  /// rows than stand there, else the one that is open.
  Map<ArtistSection, SectionReading> lists,

  /// Those of the albums and tracks in [lists], by their id.
  Map<String, CollectionMarks> albums,
  Map<String, TrackMarks> tracks,
});

/// The one provider the view model of an artist watches, so that no change
/// reaches it while its page is not drawn (see `keepWhileOpen`).
final artistReadingProvider = Provider.autoDispose
    .family<ArtistReading, ArtistPageKey>((ref, page) {
      final (:artist, :open) = page;
      final isOffline = ref.watch(offlineModeProvider);
      ListQuery queryOf(ArtistSection section, LibrarySort sort) => ListQuery(
        kind: section.kind,
        artistId: artist.artistId,
        sort: sort,
        filter: LibraryFilter.ofDownloadedOnly(isOffline),
      );
      SectionReading read(ListQuery query) =>
          (query: query, rows: ref.watch(libraryRowsProvider(query)).rows);

      // Read also below a full list, so that Back finds the overview as it was.
      final overview = {
        for (final section in ArtistSection.values)
          section: _firstRows(
            read(queryOf(section, section.firstSort)),
            section.overviewLength,
          ),
      };
      final lists = open == null
          ? overview
          : {open.section: read(queryOf(open.section, open.sort))};
      final items = [for (final list in lists.values) ...list.rows.items];
      final found = ref.watch(libraryArtistProvider(artist.artistId));
      final play = open == null
          ? _playOfArtist(ref, artist)
          // The order does not matter to whether anything plays.
          : _playOfList(ref, queryOf(open.section, open.section.firstSort));
      return (
        tabName: ref.watch(
          navigationProvider.select((navigation) => navigation.tab.label),
        ),
        syncLine: ref.watch(syncLineProvider),
        isOffline: isOffline,
        alwaysShowsRowMenu: ref
            .watch(capabilitiesProvider)
            .showsRowMenuButtonAlways,
        artist: found,
        isGone: found.isGone,
        facts: ref
            .watch(
              _artistFactsProvider((artist: artist, downloadedOnly: isOffline)),
            )
            .value,
        canPlay: play.canPlay,
        playOffReason: play.offReason,
        isPlaybackOn: ref.watch(audioPlayWhenReadyProvider),
        open: open,
        lists: lists,
        albums: watchCollectionMarks(ref, items),
        tracks: watchTrackMarks(ref, [
          for (final item in items)
            if (item case TrackItem(:final track)) track,
        ]),
      );
    });

SectionReading _firstRows(SectionReading list, int count) {
  final (:items, :failed, :failedEmpty, :loadedEmpty, :hasMore) = list.rows;
  return (
    query: list.query,
    rows: (
      items: items.take(count).toList(growable: false),
      failed: failed,
      failedEmpty: failedEmpty,
      loadedEmpty: loadedEmpty,
      hasMore: hasMore,
    ),
  );
}

({bool canPlay, String? offReason}) _playOfArtist(Ref ref, ArtistScope artist) {
  final availability = ref.watch(playbackAvailabilityProvider(artist));
  return (
    canPlay: availability.canPlay,
    offReason: playOffReasonOf(
      availability,
      isOffline: ref.watch(offlineModeProvider),
    ),
  );
}

({bool canPlay, String? offReason}) _playOfList(Ref ref, ListQuery query) {
  final canPlay = ref.watch(canPlayListProvider(QueryList(query)));
  return (
    canPlay: canPlay ?? false,
    offReason: playOffReasonOfList(
      isOffline: ref.watch(offlineModeProvider),
      onlyDownloadsPlay: ref.watch(streamsUnavailableNowProvider),
      canPlay: canPlay,
    ),
  );
}

final _artistFactsProvider = StreamProvider.autoDispose
    .family<ArtistFacts?, ({ArtistScope artist, bool downloadedOnly})>((
      ref,
      asked,
    ) {
      final (:artist, :downloadedOnly) = asked;
      return ref
          .watch(browseRepositoryProvider)
          .watchArtistFacts([artist.artistId], downloadedOnly: downloadedOnly)
          .map((facts) => facts[artist.artistId]);
    });
