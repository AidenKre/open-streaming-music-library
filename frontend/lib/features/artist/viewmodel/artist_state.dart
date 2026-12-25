import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/library_row.dart';

/// Shown when an artist could not be read and there is nothing of them to show.
const artistLoadFailedMessage = "Couldn't load this artist.";

/// Shown after the rows of a full list when the last read failed.
const artistRowsFailedMessage = "Couldn't load more of this artist.";

const _releaseSorts = [yearOption, titleOption, recentlyAddedOption];

/// A section of the overview, which has a full list of its own.
enum ArtistSection {
  /// Without single groupings.
  albums(MediaKind.albums, overviewLength: 6, sorts: _releaseSorts),
  singles(MediaKind.singles, overviewLength: 4, sorts: _releaseSorts),

  /// The singles too.
  tracks(
    MediaKind.tracks,
    overviewLength: 12,
    sorts: [albumOption, titleOption, yearOption, recentlyAddedOption],
  );

  const ArtistSection(
    this.kind, {
    required this.overviewLength,
    required this.sorts,
  });

  final MediaKind kind;

  /// How many rows the overview shows at most: the first ones by [firstSort].
  /// A page with less room shows fewer of them.
  final int overviewLength;

  /// The orders the full list offers, as its menu lists them.
  final List<LibrarySortOption> sorts;

  /// The order of the full list until another is chosen.
  LibrarySort get firstSort => sorts.first.sort;
}

final class ArtistState extends ValueEqual {
  const ArtistState({
    required this.status,
    required this.tabName,
    required this.syncLine,
    required this.header,
    required this.content,
    required this.isOffline,
    required this.alwaysShowsRowMenu,
    required this.canPlay,
    required this.playOffReason,
    required this.isPlaybackOn,
    required this.isBusy,
  }) : assert(!canPlay || playOffReason == null, 'only what is off has one');

  /// Ready once the artist and the first rows of [content] are there; no later
  /// read or sync changes that, unless the artist is gone. That is an
  /// [EmptyStatus] with `artistGoneMessage`. An [ErrorStatus] says
  /// [artistLoadFailedMessage] and can be retried. A section or list without a
  /// row is empty only when this is ready.
  final LoadStatus status;

  /// The name of the tab that is shown.
  final String tabName;

  final SyncLine syncLine;

  /// Null until it has been read, and when the artist is gone.
  final ArtistHeader? header;

  final ArtistContent content;

  /// Whether the device has no connection. The page then shows and counts only
  /// what is on this device.
  final bool isOffline;

  /// Whether the '...' of a row does not wait for a pointer over the row.
  final bool alwaysShowsRowMenu;

  /// Whether Play and Shuffle are on, for the artist or the full list.
  final bool canPlay;

  /// Why they are off; null when they are on, when the list has no tracks
  /// online, or when that is not known yet.
  final String? playOffReason;

  /// Whether the player plays, or will once it has loaded, and is not paused.
  final bool isPlaybackOn;

  /// Whether a command that plays, queues or downloads is under way.
  final bool isBusy;

  bool get canRefresh => !isOffline;

  /// Whether a track of [album] plays and is not paused.
  bool isHeard(LibraryAlbumRow album) => isPlaybackOn && album.isPlaying;

  /// How many of the tracks of [album] the page counts. Null while that is not
  /// known.
  int? trackCountOf(LibraryAlbumRow album) =>
      isOffline ? album.savedCounts?.saved : album.savedCounts?.total;

  @override
  List<Object?> get fields => [
    status,
    tabName,
    syncLine,
    header,
    content,
    isOffline,
    alwaysShowsRowMenu,
    canPlay,
    playOffReason,
    isPlaybackOn,
    isBusy,
  ];
}

final class ArtistHeader extends ValueEqual {
  const ArtistHeader({
    required this.name,
    required this.coverArtId,
    required this.facts,
  });

  final String name;

  /// Null for an artist without a picture.
  final int? coverArtId;

  /// Of what the page shows, not only of the rows read so far. Null while not
  /// known.
  final ArtistFacts? facts;

  /// Of all tracks together. Null when that of a track is not known.
  Duration? get length => durationOfSeconds(facts?.duration);

  /// How many rows the full list of [section] has. Null while not known.
  int? countOf(ArtistSection section) => switch (section) {
    ArtistSection.albums => facts?.albumCount,
    ArtistSection.singles => facts?.singleCount,
    ArtistSection.tracks => facts?.trackCount,
  };

  @override
  List<Object?> get fields => [name, coverArtId, facts];
}

/// What stands below the header.
sealed class ArtistContent extends ValueEqual {
  const ArtistContent();
}

/// The first rows of every section.
final class ArtistOverview extends ArtistContent {
  ArtistOverview({
    required List<LibraryAlbumRow> albums,
    required List<LibraryTrackRow> singles,
    required List<LibraryTrackRow> tracks,
  }) : albums = List.unmodifiable(albums),
       singles = List.unmodifiable(singles),
       tracks = List.unmodifiable(tracks);

  final List<LibraryAlbumRow> albums;
  final List<LibraryTrackRow> singles;
  final List<LibraryTrackRow> tracks;

  @override
  List<Object?> get fields => [albums, singles, tracks];
}

/// Everything of one section.
final class ArtistFullList extends ArtistContent {
  ArtistFullList({
    required this.section,
    required this.sort,
    required List<LibraryRow> rows,
    required this.moreStatus,
  }) : rows = List.unmodifiable(rows);

  final ArtistSection section;

  /// One of the `sorts` of [section].
  final LibrarySort sort;

  /// The rows read so far, in the order of the list: albums or tracks.
  final List<LibraryRow> rows;

  /// What stands after [rows]: a [LoadingStatus] while more may follow, an
  /// [ErrorStatus] with [artistRowsFailedMessage] after a failed read, else a
  /// [ReadyStatus].
  final LoadStatus moreStatus;

  @override
  List<Object?> get fields => [section, sort, rows, moreStatus];
}
