import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/album_file_facts.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/misc.dart' show ProviderListenable;
import 'package:riverpod/riverpod.dart';

/// The rows of a list in its order, read page by page and live.
final libraryRowsProvider = Provider.autoDispose
    .family<PagedWindow<LibraryItem>, ListQuery>((ref, query) {
      final library = ref.watch(browseRepositoryProvider);
      return startPagedWindow(
        ref,
        ({required limit}) => _watchRows(library, query, limit: limit),
      );
    });

/// Only the first rows of a list, `atMost` so many, live. It is never to be
/// asked for more.
final libraryFirstRowsProvider = Provider.autoDispose
    .family<PagedWindow<LibraryItem>, ({ListQuery query, int atMost})>((
      ref,
      first,
    ) {
      final library = ref.watch(browseRepositoryProvider);
      return startPagedWindow(
        ref,
        ({required limit}) => _watchRows(library, first.query, limit: limit),
        pageSize: first.atMost,
      );
    });

Stream<List<LibraryItem>> _watchRows(
  BrowseRepository library,
  ListQuery query, {
  required int limit,
}) => switch (query.kind) {
  MediaKind.artists =>
    library
        .watchArtistRows(query, limit: limit)
        .map((artists) => [for (final a in artists) ArtistItem(a)]),
  MediaKind.albums =>
    library
        .watchAlbumRows(query, limit: limit)
        .map((albums) => [for (final a in albums) AlbumItem(a)]),
  MediaKind.singles || MediaKind.tracks =>
    library
        .watchTrackRows(query, limit: limit)
        .map((tracks) => [for (final t in tracks) TrackItem(t)]),
};

/// Whether the Downloaded filter leaves out rows that [query] has without it.
/// Null while that is read, and false when it cannot be. Has the caller of
/// [ref] built again when it changes.
bool? watchIsHiddenByFilter(Ref ref, ListQuery query) {
  if (query.filter != LibraryFilter.downloaded) return false;
  final unfiltered = ListQuery(
    kind: query.kind,
    artistId: query.artistId,
    searchText: query.searchText,
  );
  final count = ref.watch(listCountProvider(unfiltered));
  return switch (count.value) {
    final value? => value > 0,
    null => count.hasError ? false : null,
  };
}

/// The facts of the artists in [rows], those of the list of [query], by their
/// id. While those of more artists are read, a provider of this has the ones
/// from before.
Stream<Map<int, ArtistFacts>> watchFactsOfArtists(
  Ref ref,
  ProviderListenable<PagedWindow<LibraryItem>> rows,
  ListQuery query,
) {
  final artistIds = _watchIds(
    ref,
    rows,
    (item) => item is ArtistItem ? item.artist.id : null,
  );
  return ref
      .watch(browseRepositoryProvider)
      .watchArtistFacts(
        artistIds,
        downloadedOnly: query.filter == LibraryFilter.downloaded,
      );
}

/// What the files of the albums in [rows] have in common, by the id of the
/// album; see [watchFactsOfArtists].
Stream<Map<int, AlbumFileFacts>> watchFileFactsOfAlbums(
  Ref ref,
  ProviderListenable<PagedWindow<LibraryItem>> rows,
) => ref
    .watch(browseRepositoryProvider)
    .watchAlbumFileFacts(
      _watchIds(ref, rows, (item) => item is AlbumItem ? item.album.id : null),
    );

/// The ids that [idOf] gives for the items in [rows]. It is a set: other places
/// in the list need no other facts.
Set<int> _watchIds(
  Ref ref,
  ProviderListenable<PagedWindow<LibraryItem>> rows,
  int? Function(LibraryItem item) idOf,
) => ref
    .watch(
      rows.select(
        (window) => ByContent({for (final item in window.items) ?idOf(item)}),
      ),
    )
    .value;

/// [facts] is null while they are not known, and in a list that shows none.
LibraryArtistRow libraryArtistRowOf(
  ArtistUI artist,
  CollectionMarks marks, {
  ArtistFacts? facts,
}) => LibraryArtistRow(
  id: ArtistItem(artist).id,
  coverArtId: artist.coverArtId,
  canPlay: marks.canPlay,
  isPlaying: marks.isPlaying,
  download: marks.download,
  savedCounts: marks.savedCounts,
  name: artist.name,
  facts: facts,
);

LibraryAlbumRow libraryAlbumRowOf(AlbumUI album, CollectionMarks marks) =>
    LibraryAlbumRow(
      id: AlbumItem(album).id,
      coverArtId: album.coverArtId,
      canPlay: marks.canPlay,
      isPlaying: marks.isPlaying,
      download: marks.download,
      savedCounts: marks.savedCounts,
      title: albumDetailTitle(album),
      artist: album.artist,
      year: album.year,
    );

LibraryTrackRow libraryTrackRowOf(TrackUI track, TrackMarks marks) =>
    LibraryTrackRow(
      id: track.uuidId,
      coverArtId: track.coverArtId,
      canPlay: marks.canPlay,
      isPlaying: marks.isPlaying,
      title: trackTitleOrUnknown(track.title),
      artist: track.artist,
      album: track.album,
      year: track.year,
      length: durationOfSeconds(track.duration),
      download: marks.download,
      offersDownload: marks.offersDownload,
      unsupportedCodec: marks.unsupportedCodec,
      isConverting: marks.isConverting,
    );
