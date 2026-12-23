/// The orders of a library list. Text compares ignoring case, an artist's or
/// album's name also without a leading "The ". An unknown value sorts after
/// every known one, and the last tie-break is the track's uuid, or the album's
/// or artist's id, so pages of one order neither overlap nor skip.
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
}
