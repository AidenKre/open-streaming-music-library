import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/download/download_queue.dart';

/// The download job of a track by title and artist, with nothing else known of
/// it but what a test gives.
DownloadJob trackJob(
  String uuid, {
  String? title = 't',
  String? artist = 'a',
  int? albumId,
  int? artistId,
  String? album,
  int? cover,
  double? seconds,
  double? masterKbps,
  int? masterBytes,
  String quality = '320',
  DownloadStatus status = const Queued(),
  String? replacesFilePath,
  String? unsupportedCodec,
}) => DownloadJob(
  track: TrackUI(
    uuidId: uuid,
    createdAt: 0,
    lastUpdated: 0,
    revision: 1,
    title: title,
    artist: artist,
    albumId: albumId,
    artistId: artistId,
    album: album,
    coverArtId: cover,
    duration: seconds,
    bitrateKbps: masterKbps,
    sampleRateHz: null,
    channels: null,
    masterSizeBytes: masterBytes,
    hasAlbumArt: cover != null,
  ),
  quality: quality,
  status: status,
  replacesFilePath: replacesFilePath,
  unsupportedCodec: unsupportedCodec,
);
