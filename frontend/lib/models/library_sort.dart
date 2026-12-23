/// The orders of a library list. Text compares ignoring case, an artist's or
/// album's name also without a leading "The ". An unknown value sorts after
/// every known one, and the last tie-break is an id, so pages of one order
/// neither overlap nor skip.
enum LibrarySort {
  /// By the track's title, or the album's or artist's name.
  title,

  /// By the track's or album's artist, then title. Artists: by name.
  artist,

  /// By year, oldest first, then title. Artists have no year: by name.
  year,

  /// By the time the track was added, newest first. An album or artist counts
  /// as added with its newest track.
  dateAdded,

  /// By the newest listen of the track, or of any track of the album or
  /// artist; what was never played comes last, by title.
  recentlyPlayed,

  /// Tracks only: album by album, by artist, or one artist's albums from the
  /// oldest year with the single groupings last.
  album,

  /// Only with a search text: by how well the search index says it matches.
  bestMatch,
}
