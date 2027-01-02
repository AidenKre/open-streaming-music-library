import 'package:collection/collection.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/order_text.dart';
import 'package:frontend/models/recently_added_item.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

/// The lists of the library and of its artists over [tracks] of the sample
/// library: what was added last is at the end of the sample.
///
/// Artists and albums are ordered as in the real library by name, artist, year
/// and the time they were added. The sample has no listens and no ranking of
/// matches, so by [LibrarySort.recentlyPlayed] and [LibrarySort.bestMatch] they
/// stand in the order of the sample. Tracks and singles always do.
final class SampleLists {
  const SampleLists(this.tracks);

  /// All that the library holds now.
  final List<TrackUI> tracks;

  List<ArtistUI> artists(ListQuery query) => [
    for (final artist in sampleLibrary.artists)
      if (_holds(query, [
        artist.name,
      ], tracks.where((track) => track.artistId == artist.id)))
        artist,
  ]..sort(_artistOrder(query));

  List<AlbumUI> albums(ListQuery query) => [
    for (final album in sampleLibrary.albums)
      if (_isBy(query, album.artistId))
        if (_holds(query, [
          album.name,
          album.artist,
        ], tracks.where((track) => track.albumId == album.id)))
          album,
  ]..sort(_albumOrder(query));

  /// The tracks of the library, or its singles, in the order of the sample.
  List<TrackUI> songs(ListQuery query) => [
    for (final track in tracks)
      if (query.kind == MediaKind.tracks || track.albumId == null)
        if (_isBy(query, track.artistId))
          if (_holds(query, [track.title, track.artist, track.album], [track]))
            track,
  ];

  /// The items of [query] with the time that each was added: an artist or album
  /// that of its newest track. By [LibrarySort.dateAdded] the newest is first,
  /// also of the tracks.
  List<RecentlyAddedItem> recentlyAdded(ListQuery query) {
    int newestOf(Iterable<TrackUI> tracks) =>
        tracks.map((track) => track.createdAt).max;
    final items = <RecentlyAddedItem>[
      ...switch (query.kind) {
        MediaKind.artists => [
          for (final artist in artists(query))
            RecentlyAddedArtist(
              artist,
              addedAt: newestOf(tracks.where((it) => it.artistId == artist.id)),
            ),
        ],
        MediaKind.albums => [
          for (final album in albums(query))
            RecentlyAddedAlbum(
              album,
              addedAt: newestOf(tracks.where((it) => it.albumId == album.id)),
            ),
        ],
        MediaKind.singles ||
        MediaKind.tracks => songs(query).map(RecentlyAddedTrack.new),
      },
    ];
    if (query.sort != LibrarySort.dateAdded) return items;
    // Those of one album were added at once, and stay in its order.
    mergeSort(items, compare: (a, b) => b.addedAt.compareTo(a.addedAt));
    return items;
  }

  /// Whether [query] asks for what the artist [id] made too.
  static bool _isBy(ListQuery query, int? id) =>
      query.artistId == null || query.artistId == id;

  int count(ListQuery query) => switch (query.kind) {
    MediaKind.artists => artists(query).length,
    MediaKind.albums => albums(query).length,
    MediaKind.singles || MediaKind.tracks => songs(query).length,
  };

  Map<int, ArtistFacts> facts(
    Iterable<int> artistIds, {
    required bool downloadedOnly,
  }) => {
    for (final id in artistIds)
      id: _factsOf([
        for (final track in tracks)
          if (track.artistId == id && (track.isDownloaded || !downloadedOnly))
            track,
      ]),
  };

  static ArtistFacts _factsOf(List<TrackUI> tracks) => ArtistFacts(
    albumCount: {for (final track in tracks) ?track.albumId}.length,
    singleCount: tracks.where((track) => track.albumId == null).length,
    trackCount: tracks.length,
    duration: tracks.fold(0, (sum, track) => sum! + track.duration!),
    coverArtIds: const [],
  );

  /// Whether an item with [names] and [tracks] is in the list of [query].
  static bool _holds(
    ListQuery query,
    List<String?> names,
    Iterable<TrackUI> tracks,
  ) {
    final wanted = query.searchText.toLowerCase();
    if (!names.nonNulls.any((name) => name.toLowerCase().contains(wanted))) {
      return false;
    }
    return query.filter == LibraryFilter.downloaded
        ? tracks.any((track) => track.isDownloaded)
        : tracks.isNotEmpty;
  }

  static int Function(ArtistUI a, ArtistUI b) _artistOrder(ListQuery query) =>
      switch (query.sort) {
        .title ||
        .artist ||
        .year => (a, b) => _sortName(a.name).compareTo(_sortName(b.name)),
        .dateAdded => (a, b) => b.id.compareTo(a.id),
        .recentlyPlayed ||
        .album ||
        .bestMatch => (a, b) => a.id.compareTo(b.id),
      };

  static int Function(AlbumUI a, AlbumUI b) _albumOrder(ListQuery query) =>
      switch (query.sort) {
        .title => _byTitle,
        .artist => (a, b) => _firstThatDiffers(
          _sortName(a.artist!).compareTo(_sortName(b.artist!)),
          _byTitle(a, b),
        ),
        .year => (a, b) => _firstThatDiffers(
          a.year!.compareTo(b.year!),
          _byTitle(a, b),
        ),
        .dateAdded => (a, b) => b.id.compareTo(a.id),
        .recentlyPlayed ||
        .album ||
        .bestMatch => (a, b) => a.id.compareTo(b.id),
      };

  static int _byTitle(AlbumUI a, AlbumUI b) =>
      _sortName(a.name!).compareTo(_sortName(b.name!));

  static int _firstThatDiffers(int first, int next) =>
      first == 0 ? next : first;

  static String _sortName(String name) => orderText(name, withoutThe: true);
}
