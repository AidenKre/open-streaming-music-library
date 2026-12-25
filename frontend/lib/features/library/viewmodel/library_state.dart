import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/row_download.dart';

/// Shown after the rows of a list when the last read failed.
const libraryRowsFailedMessage = "Couldn't load more of your library.";

/// An order that a tab offers, and what its menu calls it: 'Recently added'.
/// [LibrarySort.title] is 'Name' for artists and 'Title' for the others.
typedef LibrarySortOption = ({LibrarySort sort, String label});

final class LibraryState extends ValueEqual {
  LibraryState({
    required this.tab,
    required List<LibrarySortOption> sorts,
    required this.sort,
    required this.searchText,
    required this.isDownloadedOnly,
    required Map<MediaKind, int> counts,
    required this.status,
    required List<LibraryRow> rows,
    required this.moreStatus,
    required this.canPlay,
    required this.playOffReason,
    required this.isBusy,
    required this.shuffleLibrary,
    required this.syncLine,
    required this.canRefresh,
  }) : assert(!canPlay || playOffReason == null, 'only what is off has one'),
       sorts = List.unmodifiable(sorts),
       counts = Map.unmodifiable(counts),
       rows = List.unmodifiable(rows);

  /// The tab that is shown. All of [sorts], [sort], [status], [rows],
  /// [moreStatus] and [canPlay] are about its list.
  final MediaKind tab;

  /// The orders the tab offers, as its menu lists them.
  final List<LibrarySortOption> sorts;

  /// The order of the tab: one of [sorts].
  final LibrarySort sort;

  /// What every tab is searched for, without spaces around it; empty when there
  /// is no search. What is still being typed is not in it.
  final String searchText;

  /// Whether the Downloaded filter is on.
  final bool isDownloadedOnly;

  /// How many rows the whole list of each tab has, with [searchText] and the
  /// filter. A tab whose number is not known is not in it.
  final Map<MediaKind, int> counts;

  /// Loading until the first rows of the list are there, then ready, whatever a
  /// later read or sync brings. An [EmptyStatus] when the list was read and has
  /// no row. An [ErrorStatus] says `libraryLoadFailedMessage` and can be
  /// retried.
  final LoadStatus status;

  /// The rows read so far, in the order of the list: of one type, that of the
  /// [tab].
  final List<LibraryRow> rows;

  /// What stands after [rows]: a [LoadingStatus] while more may follow, an
  /// [ErrorStatus] with [libraryRowsFailedMessage] after a failed read, else a
  /// [ReadyStatus].
  final LoadStatus moreStatus;

  /// Whether Play and Shuffle are on for the whole list.
  final bool canPlay;

  /// Why they are off: only downloads can play now and the list has none. Null
  /// when they are on, when the list has no tracks online, and when it is not
  /// known yet whether anything can play.
  final String? playOffReason;

  /// Whether a command that plays, queues or downloads is under way.
  final bool isBusy;

  /// The button for the whole library, whatever the page shows. Null while the
  /// library on this device has no tracks, or has not been read.
  final LibraryShuffle? shuffleLibrary;

  final SyncLine syncLine;
  final bool canRefresh;

  @override
  List<Object?> get fields => [
    tab,
    sorts,
    sort,
    searchText,
    isDownloadedOnly,
    counts,
    status,
    rows,
    moreStatus,
    canPlay,
    playOffReason,
    isBusy,
    shuffleLibrary,
    syncLine,
    canRefresh,
  ];
}

/// One row of the shown list. What is not known of it is null.
sealed class LibraryRow extends ValueEqual {
  const LibraryRow({
    required this.id,
    required this.coverArtId,
    required this.canPlay,
    required this.isPlaying,
  });

  /// What the commands of a row take. No other row of its tab has it. Never
  /// shown.
  final String id;
  final int? coverArtId;

  /// Whether it, or anything in it, can play now.
  final bool canPlay;

  /// Whether the current track is this one or in it, also while that is paused.
  final bool isPlaying;

  @override
  List<Object?> get fields => [id, coverArtId, canPlay, isPlaying];
}

/// An artist or an album.
sealed class LibraryCollectionRow extends LibraryRow {
  const LibraryCollectionRow({
    required super.id,
    required super.coverArtId,
    required super.canPlay,
    required super.isPlaying,
    required this.download,
    required this.savedCounts,
  });

  /// Null while it is not known what is saved and none is on its way.
  final CollectionDownload? download;

  /// How many of its tracks are on this device, of all it has, whatever the
  /// filter. Null while that is not known.
  final ({int saved, int total})? savedCounts;

  @override
  List<Object?> get fields => [...super.fields, download, savedCounts];
}

final class LibraryArtistRow extends LibraryCollectionRow {
  const LibraryArtistRow({
    required super.id,
    required super.coverArtId,
    required super.canPlay,
    required super.isPlaying,
    required super.download,
    required super.savedCounts,
    required this.name,
    required this.facts,
  });

  final String name;

  /// With the Downloaded filter on, of what is on this device. Null until they
  /// have been read.
  final ArtistFacts? facts;

  @override
  List<Object?> get fields => [...super.fields, name, facts];
}

final class LibraryAlbumRow extends LibraryCollectionRow {
  const LibraryAlbumRow({
    required super.id,
    required super.coverArtId,
    required super.canPlay,
    required super.isPlaying,
    required super.download,
    required super.savedCounts,
    required this.title,
    required this.artist,
    required this.year,
  });

  /// As a person reads it: an album without a name has its stand-in here.
  final String title;
  final String? artist;
  final int? year;

  @override
  List<Object?> get fields => [...super.fields, title, artist, year];
}

/// A track, on the tab of the tracks or of the singles.
final class LibraryTrackRow extends LibraryRow {
  const LibraryTrackRow({
    required super.id,
    required super.coverArtId,
    required super.canPlay,
    required super.isPlaying,
    required this.title,
    required this.artist,
    required this.album,
    required this.year,
    required this.length,
    required this.download,
    required this.offersDownload,
    required this.unsupportedCodec,
    required this.isConverting,
  });

  /// As a person reads it: a track without a title has its stand-in here.
  final String title;
  final String? artist;
  final String? album;
  final int? year;
  final Duration? length;

  final RowDownload download;

  /// Online, for a track that is neither saved nor waiting nor downloading.
  final bool offersDownload;

  /// The codec of the track, as a person reads it, when this device cannot play
  /// it.
  final String? unsupportedCodec;

  /// Whether a conversion of it is queued or running.
  final bool isConverting;

  @override
  List<Object?> get fields => [
    ...super.fields,
    title,
    artist,
    album,
    year,
    length,
    download,
    offersDownload,
    unsupportedCodec,
    isConverting,
  ];
}
