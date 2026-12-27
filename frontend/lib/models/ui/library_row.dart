import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/row_download.dart';

/// One row of a library list. What is not known of it is null.
sealed class LibraryRow extends ValueEqual {
  const LibraryRow({
    required this.id,
    required this.coverArtId,
    required this.canPlay,
    required this.isPlaying,
  });

  /// What the commands of a row take. No other row of its list has it. Never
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
  /// have been read, and in a list that reads none.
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

/// A track or a single.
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
