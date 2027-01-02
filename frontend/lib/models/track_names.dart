/// Shown in place of a track's name when this device knows none. A track's
/// internal ID is never shown to a person.
const unknownTrackName = 'Unknown track';

/// Shown when an action finds that the library does not have its track any
/// more.
const trackGoneMessage = 'This track is no longer in your library.';

/// A track's title as a person reads it: [unknownTrackName] when this device
/// has no title (null, empty or only spaces), never the track's ID.
String trackTitleOrUnknown(String? title) =>
    title == null || title.trim().isEmpty ? unknownTrackName : title;

/// Whether the album tag [album] names an album. As on the server, one of only
/// spaces does not: its track is a single.
bool namesAlbum(String? album) => album != null && album.trim().isNotEmpty;

/// The name of the album of a track, or 'Single' where [album] names none.
String albumOrSingle(String? album) => namesAlbum(album) ? album! : 'Single';

/// The names a deleted track is shown with: the first non-empty one of the
/// name this device remembered, the local track's, and the server's copy;
/// null where none is known. An empty string or one of only spaces counts as
/// unknown at each place.
({String? title, String? artist}) deletedTrackNames({
  String? rememberedTitle,
  String? rememberedArtist,
  String? localTitle,
  String? localArtist,
  String? serverTitle,
  String? serverArtist,
}) {
  String? firstNonEmpty(List<String?> names) {
    for (final n in names) {
      if (n != null && n.trim().isNotEmpty) return n;
    }
    return null;
  }

  return (
    title: firstNonEmpty([rememberedTitle, localTitle, serverTitle]),
    artist: firstNonEmpty([rememberedArtist, localArtist, serverArtist]),
  );
}

/// Shown in place of an artist's name when it is not known.
const unknownArtistName = 'Unknown artist';

/// Shown in place of an album's name when it has none.
const unknownAlbumName = 'Unknown album';

/// Shown in place of an artist that the library does not have any more.
const artistGoneMessage = 'This artist is no longer in your library.';

/// Shown in place of an album that the library does not have any more.
const albumGoneMessage = 'This album is no longer in your library.';
