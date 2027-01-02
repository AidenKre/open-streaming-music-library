import 'package:frontend/models/collection_facts.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/sample_rate_text.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/stream_uris.dart';
import 'package:frontend/services/quality_presets.dart';

/// The format in which [track] is heard from [address], a file or a stream;
/// null while nothing of it is known.
String? heardFormat(TrackUI track, Uri? address) {
  if (address == null) return null;
  if (address.isScheme('file')) {
    return joinKnownFacts([
      'Downloaded copy',
      qualityLabelOrNull(track.downloadedQuality),
    ]);
  }
  final quality = streamQualityOf(address);
  final isMaster = sendsMasterFile(
    quality: quality,
    masterCodec: track.codec,
    masterBitrateKbps: track.bitrateKbps,
  );
  if (!isMaster) {
    return joinKnownFacts([
      AudioCodecFamily.nameOf(transcodedCodec),
      qualityLabel(quality),
    ]);
  }
  final sampleRate = track.sampleRateHz;
  return joinKnownFacts([
    AudioCodecFamily.labelOf(track.codec),
    if (sampleRate != null) formatSampleRate(sampleRate),
  ]);
}

/// 'Track 2 of 11', by the number that [track] has on its album. Null while one
/// of the two numbers is not known, and where they do not belong together:
/// numbers begin again on each disc and on each single.
String? placeInAlbum(TrackUI track, AlbumSummary? summary) {
  final number = track.trackNumber;
  if (number == null || summary == null || summary.album.isSingleGrouping) {
    return null;
  }
  final isOnFirstDisc = TrackUI.discOf(track.discNumber) == 1;
  final count = summary.trackCount;
  if (!isOnFirstDisc || number < 1 || number > count) return null;
  return 'Track $number of $count';
}

/// The artist, the year, the number of tracks and the length of an album, those
/// that are known. An artist's singles are no album.
List<String> factsOfAlbum(AlbumSummary? summary) {
  if (summary == null || summary.album.isSingleGrouping) return const [];
  final seconds = summary.duration;
  return [
    ?summary.album.artist,
    ...factsOfCollection(
      year: summary.album.year,
      trackCount: summary.trackCount,
      length: seconds == null ? null : Duration(seconds: seconds.round()),
    ),
  ];
}
