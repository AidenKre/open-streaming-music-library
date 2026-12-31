import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/downloads_usage.dart';

import 'downloads_page_stage.dart';

/// A download whose tags or cover changed, unless [change] says otherwise.
ChangedDownloadRow changedRow(
  String id,
  String title, {
  TrackChange change = const TagsOrArtworkChange(),
  String? quality = '192 kbps',
  bool isRedownloading = false,
  bool offersRedownload = true,
}) => ChangedDownloadRow(
  id: id,
  title: title,
  artist: 'Mira Velde',
  coverArtId: 0,
  quality: quality,
  change: change,
  isRedownloading: isRedownloading,
  offersRedownload: offersRedownload,
);

AudioChange audioChange({
  String codec = 'AAC',
  int? kbps,
  int? bytes,
  String serverCodec = 'FLAC',
  int? serverKbps,
}) => AudioChange(
  downloadedCodec: codec,
  downloadedKbps: kbps,
  downloadedBytes: bytes,
  serverCodec: serverCodec,
  serverKbps: serverKbps,
);

DamagedDownloadRow damagedRow(
  String id,
  String title, {
  String? artist = 'Mira Velde',
  String? album = 'Night Ferry',
  bool isRedownloading = false,
  bool offersRedownload = true,
}) => DamagedDownloadRow(
  id: id,
  title: title,
  artist: artist,
  coverArtId: 1,
  album: album,
  isRedownloading: isRedownloading,
  offersRedownload: offersRedownload,
);

/// The rows of the approved sheet. There the audio of 'Second Sky' changed, and
/// its codecs are left out. The app always names them, which takes a line
/// more, so here its tags changed.
final approvedChanged = [
  changedRow('c9', 'Soft Moon'),
  changedRow('c5', 'Second Sky'),
  changedRow('c1', 'Amber Garden'),
];

/// One with all that can be known of its audio, one that is being downloaded
/// again, and one of which nothing is known.
final oddChanged = [
  changedRow(
    'c8',
    'Soft Moon',
    change: audioChange(
      codec: 'AAC',
      kbps: 192,
      bytes: 5184000,
      serverCodec: 'FLAC',
      serverKbps: 960,
    ),
  ),
  changedRow(
    'c6',
    'Second Sky',
    isRedownloading: true,
    offersRedownload: false,
  ),
  changedRow(
    'c2',
    'Amber Garden',
    quality: null,
    change: const UnknownChange(),
  ),
];

/// The damaged downloads of the approved page, and one more below them.
final threeDamaged = [...twoDamaged, damagedRow('d1', 'Lantern Gate')];

final twoDamaged = [
  damagedRow('d7', 'Slow Light'),
  damagedRow('d3', 'Low Bridge'),
];

/// 70 tracks that take 352 MB, as on the approved pages.
const approvedUsage = DownloadsUsage(
  trackCount: 70,
  bytes: 352000000,
  quality: '192',
);
const approvedVolumeBytes = 32000000000;

/// The approved page with everything else that a page can have.
DownloadsState fullDownloads({bool isOffline = false}) => downloadsState(
  isOffline: isOffline,
  active: approvedActive,
  queued: approvedQueued,
  finished: approvedFinished,
  changed: [
    for (final row in approvedChanged)
      changedRow(
        row.id,
        row.title,
        change: row.change,
        offersRedownload: !isOffline,
      ),
  ],
  damaged: [
    for (final row in twoDamaged)
      damagedRow(row.id, row.title, offersRedownload: !isOffline),
  ],
  usage: approvedUsage,
  volumeBytes: approvedVolumeBytes,
);
