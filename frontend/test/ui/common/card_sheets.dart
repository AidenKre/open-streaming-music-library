import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/ui/design/tick_box.dart';

import '../design/sample_pictures.dart';
import 'card_samples.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

/// Sheets of cards, each card named for what it shows. The keyboard comes to
/// the first card of a sheet, and a mouse stands over the second.
final cardSheets = <String, List<Widget> Function()>{
  for (final kind in const <TileKind>[.track, .album, .artist])
    '${kind.name}_looks': () => _looks(kind),
  'album_play': _albumPlay,
};

/// The sheets of the framed artist card.
final artistCardSheets = <String, List<Widget> Function()>{
  'looks': () => _looks(.framedArtist),
  'buttons': _artistButtons,
  'strip': _artistStrips,
};

const _longName = 'The Orchestra of the Northern Harbour Town Hall, Live';

Widget _coverOf(TileKind kind) => switch (kind) {
  .track => samplePicture(.saltAndSignal),
  .album => samplePicture(.whiteRoom),
  .artist || .framedArtist => ClipOval(child: samplePicture(.miraVelde)),
};

List<Widget> _smallCovers(int count) => [
  for (final picture in SamplePicture.values.take(count))
    samplePicture(picture),
];

/// A card of [kind] with a picture.
Widget _tile(
  TileKind kind,
  String name, {
  List<String>? facts,
  int covers = 0,
  bool isPlaying = false,
  CollectionDownload download = const CollectionNotDownloaded(),
  bool canPlay = true,
  bool hasPlay = false,
  bool hasPause = false,
  bool hasShuffle = false,
}) => sampleTile(
  kind,
  RowReports(),
  name: name,
  facts: facts,
  cover: _coverOf(kind),
  albumCovers: _smallCovers(covers),
  isPlaying: isPlaying,
  download: download,
  canPlay: canPlay,
  hasPlay: hasPlay,
  hasPause: hasPause,
  hasShuffle: hasShuffle,
);

List<Widget> _looks(TileKind kind) {
  final isFramed = kind == .framedArtist;
  Widget tile(
    String name, {
    bool isPlaying = false,
    CollectionDownload download = const CollectionNotDownloaded(),
    bool canPlay = true,
  }) => _tile(
    kind,
    name,
    covers: isFramed ? 6 : 0,
    isPlaying: isPlaying,
    download: download,
    canPlay: canPlay,
    hasPlay: isFramed,
    hasShuffle: isFramed,
  );
  return [
    tile('With keyboard'),
    tile('Under a mouse', isPlaying: true),
    tile('At rest'),
    tile('Off', canPlay: false),
    tile('Playing', isPlaying: true, download: threeOfTwelve),
    if (!isFramed) ...[
      tile('Downloaded', download: const CollectionDownloaded()),
      tile('Not known', download: const CollectionDownloading(counts: null)),
      tile(_longName),
    ],
  ];
}

List<Widget> _albumPlay() => [
  _tile(.album, 'With keyboard', hasPlay: true),
  _tile(.album, 'Under a mouse', isPlaying: true, hasPlay: true),
  _tile(.album, 'At rest', hasPlay: true),
  _tile(.album, 'Playing', isPlaying: true, hasPlay: true),
  _tile(.album, 'Heard', isPlaying: true, hasPlay: true, hasPause: true),
  _tile(.album, 'Off', canPlay: false, hasPlay: true),
  _tile(.album, 'Without Play'),
];

/// Cards of [kind] while they are picked, with [facts] below the name.
List<Widget> pickingSheet(TileKind kind, {required List<String> facts}) => [
  for (final (name, look) in const [
    ('Ticked', TickBoxLook.ticked),
    ('Not ticked', TickBoxLook.empty),
    ('Cannot be picked', TickBoxLook.unpickable),
    ('Ticked too', TickBoxLook.ticked),
  ])
    sampleTile(
      kind,
      RowReports(),
      name: name,
      facts: facts,
      cover: _coverOf(kind),
      tickBox: look,
    ),
];

List<Widget> _artistButtons() => [
  _tile(.framedArtist, 'Only Play', covers: 3, hasPlay: true),
  _tile(.framedArtist, 'Only Shuffle', covers: 3, hasShuffle: true),
  _tile(.framedArtist, 'Both', covers: 3, hasPlay: true, hasShuffle: true),
  _tile(.framedArtist, 'None', covers: 3),
  _tile(
    .framedArtist,
    'Both off',
    covers: 3,
    canPlay: false,
    hasPlay: true,
    hasShuffle: true,
  ),
];

List<Widget> _artistStrips() => [
  for (final (name, covers) in [
    ('9, with keyboard', 9),
    ('9, under a mouse', 9),
    ('9 albums', 9),
    ('6 albums', 6),
    ('No covers', 0),
  ])
    _tile(.framedArtist, name, covers: covers, hasPlay: true, hasShuffle: true),
];
