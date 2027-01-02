import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/sample_rate_text.dart';
import 'package:frontend/models/ui/collection_facts.dart';

/// A row of 'Info': its label and its value.
typedef FactLine = (String, String);

const _unknown = 'Unknown';

/// The tags of a track as its page names them: the numbers by 'Track' and
/// 'Disc' alone.
List<FieldDescriptor> trackTagFields(List<FieldDescriptor> tags) => [
  for (final tag in tags)
    switch (_placeNames[tag.key]) {
      null => tag,
      final name => FieldDescriptor(
        key: tag.key,
        label: name,
        valueType: tag.valueType,
        editable: tag.editable,
      ),
    },
];

const _placeNames = {'track_number': 'Track', 'disc_number': 'Disc'};

/// What the fields of a track show: until the page is edited, each number with
/// its total, as '2 of 11', where that is known.
Map<String, Object?> trackTagValues(GetInfoState state) => {
  ...state.stored,
  if (!state.isEditing) ...{
    if (state.trackTotal case final total?)
      'track_number': _numberOf(state.stored['track_number'], total),
    if (state.discTotal case final total?)
      'disc_number': _numberOf(state.stored['disc_number'], total),
  },
};

String _numberOf(Object? number, int total) => '$number of $total';

/// Of a track. 'Size' is that of the file on the server; the size of a download
/// stands with 'On this device'. A size and a bit depth that are not known have
/// no line. A single has its audio in one line, 'Quality'.
List<FactLine> trackFactLines(GetInfoFacts facts, {required bool isSingle}) => [
  ('Codec', facts.codec ?? _unknown),
  if (isSingle)
    ('Quality', _qualityText(facts))
  else ...[
    ('Bitrate', _known(facts.bitrateKbps, _bitrateText)),
    ('Sample rate', _known(facts.sampleRateHz, formatSampleRate)),
    if (facts.bitDepth case final bits?) ('Bit depth', formatBitDepth(bits)),
  ],
  ('Duration', _known(facts.length, formatTrackTime)),
  ('Channels', _known(facts.channels, _channelsText)),
  if (facts.serverBytes case final bytes?) ('Size', formatBytesBriefly(bytes)),
  ('On this device', _deviceText(facts)),
  if (facts.path case final path?) ('Path', path),
];

/// Of an album or an artist. A total that is not known has no line.
List<FactLine> collectionFactLines(CollectionFacts facts) => switch (facts) {
  AlbumInfoFacts() => [
    ('Tracks', _tracksOnDiscs(facts)),
    if (facts.length case final length?) ('Length', formatTrackTime(length)),
    if (facts.format case final format?) ('Format', format),
    ?_sizeLine(facts),
    _onDeviceLine(facts, quality: facts.downloadedQuality),
    ('Added', _day(facts.addedAt)),
  ],
  ArtistInfoFacts() => [
    ('Albums', formatCount(facts.albumCount)),
    ('Singles', formatCount(facts.singleCount)),
    ('Tracks', formatCount(facts.trackCount)),
    if (facts.length case final length?)
      ('Length', formatListeningTotal(length.inSeconds.toDouble())),
    ?_sizeLine(facts),
    _onDeviceLine(facts),
    ('First added', _day(facts.addedAt)),
  ],
};

/// What stands beside Convert, for so many tracks.
String convertSentence(int tracks) => tracks == 1
    ? 'Convert this track to another format.'
    : 'Convert all ${formatCount(tracks)} tracks to another format.';

/// The name of the switch for [files] files on the server, and what it means.
/// [tracks] is how many tracks are edited, each of which may have such a file.
({String name, String note}) fileSwitchWords(
  int files, {
  required int tracks,
}) => files == 1
    ? (
        name: 'Update master file on server',
        note:
            'Rewrites the tags in the master file on the server; it may move '
            'the file.',
      )
    : (
        name: 'Update master files on server',
        note:
            'Rewrites the tags in ${files == tracks ? 'all ' : ''}'
            '${formatCount(files)} master files on the server; it may move '
            'them.',
      );

/// 'On 5 albums and 7 singles.', without what there is none of; null where
/// there is neither.
String? namePlacesSentence(NamePlaces places) {
  final parts = joinKnownFacts([
    if (places.albums.isNotEmpty)
      MediaKind.albums.countLine(places.albums.length),
    if (places.singleCount > 0) MediaKind.singles.countLine(places.singleCount),
  ], separator: ' and ');
  return parts == null ? null : 'On $parts.';
}

String _tracksOnDiscs(AlbumInfoFacts facts) {
  final tracks = formatCount(facts.trackCount);
  return switch (facts.discCount) {
    null => tracks,
    final discs => '$tracks on ${countText(discs, '1 disc', 'discs')}',
  };
}

FactLine? _sizeLine(CollectionFacts facts) => switch (facts.serverBytes) {
  null => null,
  final bytes => ('Size', '${formatBytesBriefly(bytes)} on the server'),
};

/// With [quality] that of the downloads stands in the place of 'tracks'.
FactLine _onDeviceLine(CollectionFacts facts, {String? quality}) {
  final count = '${formatCount(facts.downloadedCount)} of ';
  return (
    'On this device',
    quality == null
        ? '$count${MediaKind.tracks.countLine(facts.trackCount)}'
        : '$count${formatCount(facts.trackCount)} · $quality',
  );
}

String _day(int addedAt) =>
    const DeviceTimeFormatter().date(addedAt * Duration.millisecondsPerSecond);

String _known<T extends Object>(T? value, String Function(T value) textOf) =>
    value == null ? _unknown : textOf(value);

String _bitrateText(int kbps) => '$kbps kbps';

/// A lossy file has no bit depth: its bitrate stands in that place.
String _qualityText(GetInfoFacts facts) =>
    joinKnownFacts([
      facts.codec,
      if (facts.bitDepth case final bits?)
        formatBitDepth(bits)
      else if (facts.bitrateKbps case final kbps?)
        _bitrateText(kbps),
      if (facts.sampleRateHz case final hz?) formatSampleRate(hz),
    ]) ??
    _unknown;

String _channelsText(int channels) => switch (channels) {
  1 => '1 (mono)',
  2 => '2 (stereo)',
  _ => '$channels',
};

String _deviceText(GetInfoFacts facts) {
  if (facts.isDownloadDamaged) return 'Downloaded, but the file looks damaged';
  if (!facts.isOnDevice) return 'Streamed, not downloaded';
  return joinKnownFacts([
    'Downloaded',
    facts.deviceQuality,
    if (facts.deviceBytes case final bytes?) formatBytesBriefly(bytes),
  ])!;
}
