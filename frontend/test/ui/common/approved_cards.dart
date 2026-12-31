import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/artist_card.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/design/sign.dart';

import '../design/sample_pictures.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// A card where an approved page has it. [words] are texts it types, each with
/// the top left corner of its letters, [cover] is its cover or picture, [play]
/// its button that plays or pauses, [tick] the middle of its tick and [strip]
/// its small covers.
typedef DrawnCard = ({
  Rect at,
  Widget card,
  Map<String, Offset> words,
  Rect cover,
  ({Rect at, OsmlSign sign})? play,
  Offset? tick,
  List<Rect> strip,
});

/// The cards of an approved page. A mouse stands at [mouse].
class DrawnCards {
  const DrawnCards(
    this.page,
    this.screen,
    this.cards, {
    this.mouse,
    this.isApprovedInLight = true,
  });

  final String page;
  final Size screen;
  final List<DrawnCard> Function(PictureOf pictureOf) cards;
  final Offset? mouse;
  final bool isApprovedInLight;
}

final approvedCards = [
  const DrawnCards('albums', _compact, _albumsOnCompact),
  const DrawnCards('albums', _wide, _albumsOnWide),
  const DrawnCards('home', _compact, _homeOnCompact),
  const DrawnCards('home', _wide, _homeOnWide),
  const DrawnCards(
    'artist',
    _compact,
    _artistOnCompact,
    isApprovedInLight: false,
  ),
  const DrawnCards('artist', _wide, _artistOnWide, isApprovedInLight: false),
  const DrawnCards(
    'artists_select',
    _compact,
    _pickedOnCompact,
    isApprovedInLight: false,
  ),
  const DrawnCards(
    'artists_select',
    _wide,
    _pickedOnWide,
    isApprovedInLight: false,
  ),
  const DrawnCards('artists', _wide, _artistsOnWide, mouse: Offset(400, 560)),
];

void _ignore(String _) {}

List<RowAction> _actions() => [
  RowAction(label: 'Play next', onTap: () {}),
  RowAction(label: 'Queue', sign: .add, onTap: () {}),
];

typedef _Album = ({String title, String facts, SamplePicture picture});

/// An album with its cover at [cover] and its words from [words] on. The
/// approved page cuts the title Northbound Light, which stands whole here.
DrawnCard _album(
  _Album album,
  PictureOf pictureOf, {
  required Rect at,
  required Rect cover,
  required Offset words,
  double? coverSize,
  bool isPlaying = false,
  bool hasPlay = false,
}) => (
  at: at,
  card: Card(
    id: 'album ${album.title}',
    kind: .album,
    cover: pictureOf(album.picture),
    coverSize: coverSize,
    title: album.title,
    factLines: [album.facts],
    isPlaying: isPlaying,
    actions: _actions(),
    onTap: _ignore,
    onPlay: hasPlay ? _ignore : null,
    onPause: hasPlay && isPlaying ? _ignore : null,
  ),
  words: {album.title: words, album.facts: words.translate(0, 19)},
  cover: cover,
  play: hasPlay
      ? (
          at: Rect.fromLTWH(cover.right - 44, cover.bottom - 44, 44, 44),
          sign: isPlaying ? .pause : .play,
        )
      : null,
  tick: null,
  strip: const [],
);

const _Album _whiteRoom = (
  title: 'White Room',
  facts: 'Mira Velde',
  picture: .whiteRoom,
);
const _Album _signalFires = (
  title: 'Signal Fires',
  facts: 'Halcyon Pier',
  picture: .signalFires,
);
const _Album _longDivision = (
  title: 'Long Division',
  facts: 'The Quiet Engines',
  picture: .longDivision,
);
const _Album _twoLamps = (
  title: 'Two Lamps',
  facts: 'Lantern Coast',
  picture: .twoLamps,
);
const _Album _nightGlass = (
  title: 'Night Glass',
  facts: 'Mira Velde',
  picture: .nightGlass,
);
const _Album _lowTideHymns = (
  title: 'Low Tide Hymns',
  facts: 'The Quiet Engines',
  picture: .lowTideHymns,
);

DrawnCard _compactAlbum(
  _Album album,
  PictureOf pictureOf, {
  required double left,
  required double top,
}) => _album(
  album,
  pictureOf,
  at: Rect.fromLTWH(left, top, 180, 226),
  cover: Rect.fromLTWH(left + 7, top + 7, 166, 166),
  words: Offset(left + 5, top + 185),
);

List<DrawnCard> _albumsOnCompact(PictureOf pictureOf) => [
  for (final (index, album) in const [
    _whiteRoom,
    _signalFires,
    _longDivision,
    _twoLamps,
  ].indexed)
    _compactAlbum(
      album,
      pictureOf,
      left: 15 + 180.0 * (index % 2),
      top: 273 + 233.0 * (index ~/ 2),
    ),
];

List<DrawnCard> _homeOnCompact(PictureOf pictureOf) => [
  for (final (index, album) in const [_nightGlass, _lowTideHymns].indexed)
    _compactAlbum(album, pictureOf, left: 15 + 180.0 * index, top: 487),
];

const _albums = <_Album>[
  _whiteRoom,
  _signalFires,
  _longDivision,
  _twoLamps,
  (title: 'Weather Report', facts: 'Tessel Grey', picture: .weatherReport),
  (title: 'Ferry Songs', facts: 'Oda Brink', picture: .ferrySongs),
  (title: 'Grey Weather', facts: 'Tessel Grey', picture: .greyWeather),
  (title: 'Northbound Light', facts: 'Tessel Grey', picture: .northboundLight),
  (title: 'Lamp Row', facts: 'Halcyon Pier', picture: .lampRow),
  (title: 'Tidal Glass', facts: 'Halcyon Pier', picture: .tidalGlass),
];

List<DrawnCard> _albumsOnWide(PictureOf pictureOf) => [
  for (final (index, album) in _albums.indexed)
    if ((38 + 163.0 * (index % 5), 182 + 202.0 * (index ~/ 5)) case (
      final left,
      final top,
    ))
      _album(
        album,
        pictureOf,
        at: Rect.fromLTWH(left, top, 156, 200),
        cover: Rect.fromLTWH(left + 8, top + 8, 140, 140),
        words: Offset(left + 6, top + 160),
      ),
];

List<DrawnCard> _homeOnWide(PictureOf pictureOf) => [
  for (final (index, album) in const <_Album>[
    (title: 'Salt and Signal', facts: 'Mira Velde', picture: .saltAndSignal),
    _nightGlass,
    _lowTideHymns,
    (title: 'Cinder Road', facts: 'Oda Brink', picture: .cinderRoad),
    (title: 'Harbour Lights', facts: 'Halcyon Pier', picture: .harbourLights),
  ].indexed)
    _album(
      album,
      pictureOf,
      at: Rect.fromLTWH(58 + 164.0 * index, 438, 160, 180),
      cover: Rect.fromLTWH(66 + 164.0 * index, 446, 118, 118),
      words: Offset(64 + 164.0 * index, 576),
      coverSize: 118,
      isPlaying: index == 0,
    ),
];

/// The albums of Mira Velde: title, year, number of tracks and cover.
const _albumsOfMira = <(String, int, int, SamplePicture)>[
  ('Salt and Signal', 2019, 11, .saltAndSignal),
  ('Paper Hearts', 2020, 9, .paperHearts),
  ('Quiet Hours', 2022, 10, .quietHours),
  ('Night Glass', 2024, 8, .nightGlass),
  ('White Room', 2025, 11, .whiteRoom),
];

/// The first three of a shelf that goes on past the edge of the screen. Each
/// title has two lines.
List<DrawnCard> _artistOnCompact(PictureOf pictureOf) => [
  for (final (index, (title, year, _, picture))
      in _albumsOfMira.take(3).indexed)
    if ((15 + 107.0 * index, title.lastIndexOf(' ')) case (
      final left,
      final lineBreak,
    ))
      (
        at: Rect.fromLTWH(left, 197, 107, 175),
        card: Card(
          id: 'album $title',
          kind: .album,
          cover: pictureOf(picture),
          title: title,
          factLines: ['$year'],
          isPlaying: index == 0,
          actions: _actions(),
          onTap: _ignore,
          onPlay: _ignore,
          onPause: index == 0 ? _ignore : null,
        ),
        words: {
          title.substring(0, lineBreak): Offset(left + 5, 309),
          title.substring(lineBreak + 1): Offset(left + 5, 328),
          '$year': Offset(left + 5, 347),
        },
        cover: Rect.fromLTWH(left + 7, 204, 93, 93),
        play: (
          at: Rect.fromLTWH(left + 56, 253, 44, 44),
          sign: index == 0 ? .pause : .play,
        ),
        tick: null,
        strip: const [],
      ),
];

List<DrawnCard> _artistOnWide(PictureOf pictureOf) => [
  for (final (index, (title, year, tracks, picture)) in _albumsOfMira.indexed)
    _album(
      (title: title, facts: '$year · $tracks tracks', picture: picture),
      pictureOf,
      at: Rect.fromLTWH(58 + 194.0 * index, 380, 186, 160),
      cover: Rect.fromLTWH(66 + 194.0 * index, 388, 96, 96),
      words: Offset(64 + 194.0 * index, 496),
      coverSize: 96,
      isPlaying: index == 0,
      hasPlay: true,
    ),
];

/// Artists while some are picked: name, two lines of facts, picture and whether
/// it is ticked.
const _picked = <(String, String, String, SamplePicture, bool)>[
  ('Halcyon Pier', '6 albums', '54 tracks', .halcyonPier, false),
  ('Lantern Coast', '3 albums', '28 tracks', .lanternCoast, false),
  ('Mira Velde', '5 albums · 7 singles', '56 tracks', .miraVelde, true),
  ('Oda Brink', '2 albums', '20 tracks', .odaBrink, true),
  ('The Quiet Engines', '4 albums', '37 tracks', .theQuietEngines, true),
  ('Tessel Grey', '3 albums', '24 tracks', .tesselGrey, false),
];

/// With as many lines as [words] has places. [tick] is the middle of its tick
/// box.
DrawnCard _pickable(
  (String, String, String, SamplePicture, bool) artist,
  PictureOf pictureOf, {
  required Rect at,
  required Rect cover,
  required List<Offset> words,
  required Offset tick,
}) {
  final (name, first, second, picture, isTicked) = artist;
  final lines = [first, second].take(words.length - 1).toList();
  return (
    at: at,
    card: Card(
      id: 'artist $name',
      kind: .artist,
      cover: ClipOval(child: pictureOf(picture)),
      title: name,
      factLines: lines,
      tickBox: isTicked ? .ticked : .empty,
      onTap: _ignore,
    ),
    words: {
      for (final (index, line) in [name, ...lines].indexed) line: words[index],
    },
    cover: cover,
    play: null,
    tick: isTicked ? tick : null,
    strip: const [],
  );
}

/// The bar of the selection covers the names of the second line.
List<DrawnCard> _pickedOnCompact(PictureOf pictureOf) => [
  for (final (index, artist) in _picked.take(4).indexed)
    if ((15 + 180.0 * (index % 2), 277 + 233.0 * (index ~/ 2)) case (
      final left,
      final top,
    ))
      _pickable(
        artist,
        pictureOf,
        at: Rect.fromLTWH(left, top, 180, 226),
        cover: Rect.fromLTWH(left + 13, top + 13, 154, 154),
        words: [Offset(left + 5, top + 185), Offset(left + 5, top + 204)],
        tick: Offset(left + 25, top + 25),
      ),
];

List<DrawnCard> _pickedOnWide(PictureOf pictureOf) => [
  for (final (index, artist) in _picked.indexed)
    if ((36 + 200.0 * (index % 4), 190 + 272.0 * (index ~/ 4)) case (
      final left,
      final top,
    ))
      _pickable(
        artist,
        pictureOf,
        at: Rect.fromLTWH(left, top, 184, 262),
        cover: Rect.fromLTWH(left + 20, top + 20, 144, 144),
        words: [
          Offset(left + 12, top + 192),
          Offset(left + 12, top + 212),
          Offset(left + 12, top + 230),
        ],
        tick: Offset(left + 30, top + 30),
      ),
];

typedef _Artist = ({
  String name,
  List<String> facts,
  SamplePicture picture,
  List<SamplePicture> albums,
});

const _artists = <_Artist>[
  (
    name: 'Halcyon Pier',
    facts: ['6 albums · 54 tracks', '194 min'],
    picture: .halcyonPier,
    albums: [
      .glassHarbour,
      .paleLight,
      .harbourLights,
      .tidalGlass,
      .lampRow,
      .signalFires,
    ],
  ),
  (
    name: 'Lantern Coast',
    facts: ['3 albums · 28 tracks', '105 min'],
    picture: .lanternCoast,
    albums: [.paperOrchard, .hollowSeason, .twoLamps],
  ),
  (
    name: 'Mira Velde',
    facts: ['5 albums · 7 singles · 56 tracks', '202 min'],
    picture: .miraVelde,
    albums: [
      .saltAndSignal,
      .paperHearts,
      .quietHours,
      .nightGlass,
      .whiteRoom,
    ],
  ),
  (
    name: 'Oda Brink',
    facts: ['2 albums · 20 tracks', '68 min'],
    picture: .odaBrink,
    albums: [.cinderRoad, .ferrySongs],
  ),
];

/// The first four artists of the page: a bar covers the others. The third one
/// is hovered. A page for a mouse has '...' after the actions, which the
/// approved one leaves out, as is done here.
List<DrawnCard> _artistsOnWide(PictureOf pictureOf) => [
  for (final (index, artist) in _artists.indexed)
    if ((48 + 408.0 * (index % 2), 192 + 252.0 * (index ~/ 2)) case (
      final left,
      final top,
    ))
      (
        at: Rect.fromLTWH(left, top, 376, 234),
        card: ArtistCard(
          id: 'artist ${artist.name}',
          cover: ClipOval(child: pictureOf(artist.picture)),
          name: artist.name,
          factLines: artist.facts,
          albumCovers: [for (final album in artist.albums) pictureOf(album)],
          actions: _actions(),
          onTap: _ignore,
          onPlay: _ignore,
          onShuffle: _ignore,
        ),
        words: {
          artist.name: Offset(left + 118, top + 24),
          artist.facts.first: Offset(left + 118, top + 50),
          artist.facts.last: Offset(left + 118, top + 72),
          'SHUFFLE': Offset(left + 204.2, top + 133),
          if (index == 2) ...const {
            'PLAY NEXT': Offset(265, 640),
            'QUEUE': Offset(366, 640),
          },
        },
        cover: Rect.fromLTWH(left + 20, top + 22, 80, 80),
        play: (at: Rect.fromLTWH(left + 16, top + 120, 120, 44), sign: .play),
        tick: null,
        strip: [
          for (var at = 0; at < artist.albums.length; at++)
            if (index != 2 || at < 4)
              Rect.fromLTWH(left + 18 + 50 * at, top + 184, 38, 38),
        ],
      ),
];
