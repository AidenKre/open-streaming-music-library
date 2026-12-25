import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

/// The rows of a list in its order, read page by page and live.
final libraryRowsProvider = Provider.autoDispose
    .family<PagedWindow<LibraryItem>, ListQuery>((ref, query) {
      final library = ref.watch(browseRepositoryProvider);
      return startPagedWindow(
        ref,
        ({required limit}) => switch (query.kind) {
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
        },
      );
    });

/// [facts] is null while they are not known, and in a list that shows none.
LibraryArtistRow libraryArtistRowOf(
  ArtistUI artist,
  CollectionMarks marks, {
  required ArtistFacts? facts,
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
