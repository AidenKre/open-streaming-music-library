/// The orders of a library list. Text compares ignoring case, accents and the
/// white space around it, an artist's or album's name also without a leading
/// "The ". An unknown value sorts after every known one, but a missing disc or
/// track number before them. The last tie-break is an id, so pages of one order
/// neither overlap nor skip.
enum LibrarySort {
  /// By the track's title, or the album's or artist's name.
  title,

  /// By the track's or album's artist, then title. Artists: by name.
  artist,

  /// By year, oldest first, then title. Artists have no year: by name.
  year,

  /// By the time the track was added, newest first; tracks added at one time
  /// album by album, each in its own order. An album or artist counts as added
  /// with its newest track.
  dateAdded,

  /// By the newest listen of the track, or of any track of the album or
  /// artist; what was never played comes last, by title.
  recentlyPlayed,

  /// Tracks only: by the artist each track names, then album by album; a track
  /// that names another artist than its album stands with that artist. Of one
  /// artist: that artist's albums from the oldest year with the single
  /// groupings last, each whole, whatever artist its tracks name.
  album,

  /// Only with a search text: by how well it matches, best first.
  bestMatch,
}

/// An order that a list offers, and what its menu calls it.
typedef LibrarySortOption = ({LibrarySort sort, String label});

const recentlyAddedOption = (
  sort: LibrarySort.dateAdded,
  label: 'Recently added',
);
const nameOption = (sort: LibrarySort.title, label: 'Name A–Z');
const titleOption = (sort: LibrarySort.title, label: 'Title');
const artistOption = (sort: LibrarySort.artist, label: 'Artist');
const yearOption = (sort: LibrarySort.year, label: 'Year');
const albumOption = (sort: LibrarySort.album, label: 'Album');
