import 'package:frontend/models/app/value_equal.dart';

/// What the Info of an album or an artist lists. The tracks count whether they
/// are downloaded or not. A total is null while it is not known of one of the
/// tracks.
sealed class CollectionFacts extends ValueEqual {
  const CollectionFacts({
    required this.trackCount,
    required this.length,
    required this.serverBytes,
    required this.downloadedCount,
    required this.addedAt,
  });

  final int trackCount;
  final Duration? length;

  /// The size of the files on the server.
  final int? serverBytes;

  /// How many of the tracks are on this device.
  final int downloadedCount;

  /// In seconds, as `TrackUI.createdAt`: that of the newest track of an album,
  /// and of the first track of an artist.
  final int addedAt;

  @override
  List<Object?> get fields => [
    trackCount,
    length,
    serverBytes,
    downloadedCount,
    addedAt,
  ];
}

final class AlbumInfoFacts extends CollectionFacts {
  const AlbumInfoFacts({
    required super.trackCount,
    required super.length,
    required super.serverBytes,
    required super.downloadedCount,
    required super.addedAt,
    required this.format,
    required this.discCount,
    required this.downloadedQuality,
  });

  /// When all tracks have one codec, that with the bit depth and sample rate
  /// they share: 'FLAC · 16 bit · 44.1 kHz (all 11)'. Else how many have each
  /// codec: 'FLAC 9, MP3 2'. Null when no codec is known.
  final String? format;

  /// How many discs the tracks are on; null while one has no disc number.
  final int? discCount;

  /// The quality that all downloaded tracks were downloaded in, as a person
  /// reads it ('192 kbps'); null when there is no such one.
  final String? downloadedQuality;

  @override
  List<Object?> get fields => [
    ...super.fields,
    format,
    discCount,
    downloadedQuality,
  ];
}

final class ArtistInfoFacts extends CollectionFacts {
  const ArtistInfoFacts({
    required super.trackCount,
    required super.length,
    required super.serverBytes,
    required super.downloadedCount,
    required super.addedAt,
    required this.albumCount,
    required this.singleCount,
  });

  final int albumCount;
  final int singleCount;

  @override
  List<Object?> get fields => [...super.fields, albumCount, singleCount];
}

/// Where an artist's name stands, and so where a new one shows.
final class NamePlaces extends ValueEqual {
  NamePlaces({required List<NamedAlbum> albums, required this.singleCount})
    : albums = List.unmodifiable(albums);

  final List<NamedAlbum> albums;
  final int singleCount;

  @override
  List<Object?> get fields => [albums, singleCount];
}

/// An album with the name of an artist on some of its tracks, or on all.
final class NamedAlbum extends ValueEqual {
  const NamedAlbum({
    required this.albumId,
    required this.title,
    required this.year,
    required this.coverArtId,
    required this.trackCount,
  });

  final int albumId;

  /// As a person reads it.
  final String title;

  /// Null when it is not known.
  final int? year;
  final int? coverArtId;

  /// How many of its tracks have the name.
  final int trackCount;

  @override
  List<Object?> get fields => [albumId, title, year, coverArtId, trackCount];
}
