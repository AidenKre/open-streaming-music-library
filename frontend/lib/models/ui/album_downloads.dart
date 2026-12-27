import 'package:drift/drift.dart';
import 'package:frontend/models/app/value_equal.dart';

/// What is downloaded of one album.
final class AlbumDownloads extends ValueEqual {
  const AlbumDownloads({
    required this.albumId,
    required this.title,
    required this.trackCount,
    required this.bytes,
  });

  final int albumId;
  final String? title;

  /// The number of downloaded tracks.
  final int trackCount;

  /// The room they take on this device; null when it is not known for each.
  final int? bytes;

  factory AlbumDownloads.fromQueryRow(QueryRow row) => AlbumDownloads(
    albumId: row.read<int>('id'),
    title: row.readNullable<String>('name'),
    trackCount: row.read<int>('track_count'),
    bytes: row.readNullable<int>('downloaded_bytes'),
  );

  @override
  List<Object?> get fields => [albumId, title, trackCount, bytes];
}

/// The first albums of a list of downloads by album, and how many the whole
/// list has.
typedef DownloadsByAlbum = ({List<AlbumDownloads> albums, int albumCount});
