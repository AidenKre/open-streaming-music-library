import 'package:drift/drift.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/known_total.dart';
import 'package:frontend/models/track_names.dart';

class TrackUI {
  final String uuidId;
  final String? filePath;
  final int createdAt;
  final int lastUpdated;
  // Monotonic server revision: an edit or a deletion names the one it is of.
  final int revision;
  final String? title;
  final String? artist;
  final String? album;
  final String? albumArtist;
  final int? artistId;
  final int? albumId;
  final int? year;
  final String? date;
  final String? genre;
  final int? trackNumber;
  final int? discNumber;
  final String? codec;
  // Audio properties: null when the server doesn't know them; 0 is a real
  // reading.
  final double? duration;
  final double? bitrateKbps;
  final int? sampleRateHz;
  final int? channels;
  // Bit depth of the file on the server. Null for a lossy file, or while
  // unknown.
  final int? bitDepth;
  // Size in bytes of the file on the server, null while unknown; the size of
  // this device's download is [fileSizeBytes].
  final int? masterSizeBytes;
  final bool hasAlbumArt;
  final int? coverArtId;
  // Bitrate of the file actually on disk. Null until a download completes.
  final int? downloadedBitrateKbps;
  // Size in bytes of the file on disk. Null until a download completes.
  final int? fileSizeBytes;
  // Quality preset that produced this download (e.g. 'original', '320').
  // Distinct from `downloadedBitrateKbps`, which is the actual on-disk
  // bitrate — for passthrough downloads the two can differ.
  final String? downloadedQuality;
  // The server revision this download is current as of (see the column's
  // doc comment on `Tracks`). Compared against `revision` to detect a
  // server-side change (audio, tags or artwork) the local file predates.
  final int? downloadedAtRevision;
  // The codec actually written to disk (see the column's doc comment on
  // `Tracks` for where it comes from).
  final String? downloadedCodec;
  // Re-arms when `revision` climbs past this value again after a dismiss.
  final int? staleDismissedAtRevision;
  // A download that failed to play although its file exists (see the
  // column's doc comment on `Tracks`). The file and its download columns
  // are kept, but it is not a usable download: the track streams online and
  // is skipped offline until it is re-downloaded.
  final String? damagedFilePath;

  /// A usable download: a recorded file that is not marked damaged. Dart
  /// mirror of `usableDownloadPredicate` (database.dart).
  bool get isDownloaded => filePath != null && damagedFilePath == null;

  /// The download failed to play and is kept for the user to re-download
  /// or delete.
  bool get isDownloadDamaged => damagedFilePath != null;

  /// A downloaded file whose track has since changed on the server (its
  /// revision moved past the one this file is current as of) and the user
  /// hasn't dismissed this particular change.
  ///
  /// Dart mirror of `staleDownloadPredicate` (database.dart), which is the
  /// rule the banner's SQL query filters on; `track_ui_test.dart` asserts the
  /// two agree over every null/ordering combination.
  bool get isStaleDownload {
    if (!isDownloaded || downloadedAtRevision == null) return false;
    if (revision <= downloadedAtRevision!) return false;
    if (staleDismissedAtRevision == null) return true;
    return revision > staleDismissedAtRevision!;
  }

  /// [filePath] as shown to the user (a damaged copy keeps its path), or '—'
  /// when the track has no local file. Features show this and never read the
  /// path.
  String get localPathLabel => filePath ?? '\u2014';

  /// The current value of the editable field [key] (a key of
  /// `defaultEditableTrackFields`); null for an unknown key.
  Object? editableValue(String key) => switch (key) {
    'title' => title,
    'artist' => artist,
    'album' => album,
    'album_artist' => albumArtist,
    'year' => year,
    'date' => date,
    'genre' => genre,
    'track_number' => trackNumber,
    'disc_number' => discNumber,
    _ => null,
  };

  /// [editableValue] of every editable field, by its key.
  Map<String, Object?> get editableTags => {
    for (final key in editableMetadataColumns) key: editableValue(key),
  };

  String get subtitle =>
      [artist ?? unknownArtistName, album].whereType<String>().join(' \u2014 ');

  const TrackUI({
    required this.uuidId,
    this.filePath,
    required this.createdAt,
    required this.lastUpdated,
    required this.revision,
    this.title,
    this.artist,
    this.album,
    this.albumArtist,
    this.artistId,
    this.albumId,
    this.year,
    this.date,
    this.genre,
    this.trackNumber,
    this.discNumber,
    this.codec,
    required this.duration,
    required this.bitrateKbps,
    required this.sampleRateHz,
    required this.channels,
    this.bitDepth,
    this.masterSizeBytes,
    required this.hasAlbumArt,
    this.coverArtId,
    this.downloadedBitrateKbps,
    this.fileSizeBytes,
    this.downloadedQuality,
    this.downloadedAtRevision,
    this.downloadedCodec,
    this.staleDismissedAtRevision,
    this.damagedFilePath,
  });

  /// `m:ss` (or longer), or '—' when the duration is unknown.
  String get formattedDuration {
    final duration = this.duration;
    if (duration == null) return '—';
    return formatTrackDuration(duration);
  }

  factory TrackUI.fromQueryRow(QueryRow row) {
    return TrackUI(
      uuidId: row.read<String>('uuid_id'),
      filePath: row.readNullable<String>('file_path'),
      createdAt: row.read<int>('created_at'),
      lastUpdated: row.read<int>('last_updated'),
      revision: row.read<int>('revision'),
      title: row.readNullable<String>('title'),
      artist: row.readNullable<String>('artist'),
      album: row.readNullable<String>('album'),
      albumArtist: row.readNullable<String>('album_artist'),
      artistId: row.readNullable<int>('artist_id'),
      albumId: row.readNullable<int>('album_id'),
      year: row.readNullable<int>('year'),
      date: row.readNullable<String>('date'),
      genre: row.readNullable<String>('genre'),
      trackNumber: row.readNullable<int>('track_number'),
      discNumber: row.readNullable<int>('disc_number'),
      codec: row.readNullable<String>('codec'),
      duration: row.readNullable<double>('duration'),
      bitrateKbps: row.readNullable<double>('bitrate_kbps'),
      sampleRateHz: row.readNullable<int>('sample_rate_hz'),
      channels: row.readNullable<int>('channels'),
      bitDepth: row.readNullable<int>('bit_depth'),
      masterSizeBytes: row.readNullable<int>('master_size_bytes'),
      hasAlbumArt: row.read<bool>('has_album_art'),
      coverArtId: row.readNullable<int>('cover_art_id'),
      downloadedBitrateKbps: row.readNullable<int>('downloaded_bitrate_kbps'),
      fileSizeBytes: row.readNullable<int>('file_size_bytes'),
      downloadedQuality: row.readNullable<String>('downloaded_quality'),
      downloadedAtRevision: row.readNullable<int>('downloaded_at_revision'),
      downloadedCodec: row.readNullable<String>('downloaded_codec'),
      staleDismissedAtRevision: row.readNullable<int>(
        'stale_dismissed_at_revision',
      ),
      damagedFilePath: _damagedFilePath(row),
    );
  }

  /// The kept damaged copy's path. Every track query selects this column
  /// (`trackSelectColumns`). A row without it comes from a query that forgot
  /// it and fails here: drift reads a missing column as null, which would show
  /// the track as "not damaged" (unknown is not false).
  static String? _damagedFilePath(QueryRow row) {
    if (!row.data.containsKey('damaged_file_path')) {
      throw StateError('track row without damaged_file_path');
    }
    return row.readNullable<String>('damaged_file_path');
  }
}

/// The size in bytes of the files of [tracks] on the server; null when that of
/// any of them is unknown.
int? totalMasterSizeBytes(Iterable<TrackUI> tracks) =>
    knownTotal(tracks.map((track) => track.masterSizeBytes));
