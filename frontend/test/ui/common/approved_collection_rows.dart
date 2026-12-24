import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/album_row.dart';
import 'package:frontend/ui/common/artist_row.dart';
import 'package:frontend/ui/common/row_action.dart';

import '../design/covered_page_sample.dart' show SamplePicture;

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// A row where an approved page has it. [words] are the texts it types, each
/// with the top left corner of its letters, [cover] is its picture, and [rule]
/// the left end of the thin rule below it, null where there is none.
typedef DrawnCollectionRow = ({
  Rect at,
  Widget row,
  Map<String, Offset> words,
  Rect cover,
  Offset? rule,
});

/// Gives the widget that shows a picture.
typedef PictureOf = Widget Function(SamplePicture picture);

/// The album or artist rows of an approved page. A mouse stands at [mouse].
class DrawnCollectionRows {
  const DrawnCollectionRows(
    this.page,
    this.screen,
    this.rows, {
    this.mouse,
    this.isApprovedInLight = true,
  });

  final String page;
  final Size screen;
  final List<DrawnCollectionRow> Function(PictureOf pictureOf) rows;
  final Offset? mouse;
  final bool isApprovedInLight;
}

final approvedCollectionRows = [
  const DrawnCollectionRows('artists', _compact, _artistsOnCompact),
  const DrawnCollectionRows('search', _compact, _foundOnCompact),
  const DrawnCollectionRows(
    'search',
    _wide,
    _foundOnWide,
    mouse: Offset(240, 285),
  ),
  const DrawnCollectionRows(
    'recently_added',
    _compact,
    _addedOnCompact,
    isApprovedInLight: false,
  ),
  const DrawnCollectionRows(
    'recently_added',
    _wide,
    _addedOnWide,
    mouse: Offset(600, 376),
    isApprovedInLight: false,
  ),
];

void _ignore(String _) {}
void _ignoreMenu(String _, Rect _) {}

List<RowAction> _actions() => [
  RowAction(label: 'Play next', onTap: () {}),
  RowAction(label: 'Queue', sign: .add, onTap: () {}),
];

const _artists = <(String, String, String, SamplePicture)>[
  ('Halcyon Pier', '6 albums', '54 tracks · 194 min', .halcyonPier),
  ('Lantern Coast', '3 albums', '28 tracks · 105 min', .lanternCoast),
  ('Mira Velde', '5 albums · 7 singles', '56 tracks · 202 min', .miraVelde),
  ('Oda Brink', '2 albums', '20 tracks · 68 min', .odaBrink),
  ('The Quiet Engines', '4 albums', '37 tracks · 136 min', .theQuietEngines),
  ('Tessel Grey', '3 albums', '24 tracks · 83 min', .tesselGrey),
];

/// The approved page has a Play with its word where the row has two round
/// buttons.
List<DrawnCollectionRow> _artistsOnCompact(PictureOf pictureOf) => [
  for (final (index, (name, first, second, picture)) in _artists.indexed)
    if (278.0 + 70 * index case final top)
      (
        at: Rect.fromLTWH(0, top, 390, 70),
        row: ArtistRow(
          id: 'artist-$index',
          cover: ClipOval(child: pictureOf(picture)),
          name: name,
          factLines: [first, second],
          ruled: true,
          actions: _actions(),
          onTap: _ignore,
          onPlay: _ignore,
          onShuffle: _ignore,
          onLongPress: _ignoreMenu,
        ),
        words: {
          name: Offset(68, top + 4),
          first: Offset(68, top + 24),
          second: Offset(68, top + 42),
        },
        cover: Rect.fromLTWH(17, top + 7, 38, 38),
        rule: Offset(16, top + 64),
      ),
];

ArtistRow _found(PictureOf pictureOf, String facts) => ArtistRow(
  id: 'artist-2',
  cover: ClipOval(child: pictureOf(.miraVelde)),
  name: 'Mira Velde',
  factLines: [facts],
  actions: _actions(),
  onTap: _ignore,
  onLongPress: _ignoreMenu,
  onRightClick: _ignoreMenu,
  onMore: _ignoreMenu,
);

/// The approved page has '>' in the place of '...', and a picture that is 6
/// pixels smaller than on the page of all artists.
List<DrawnCollectionRow> _foundOnCompact(PictureOf pictureOf) => [
  (
    at: const Rect.fromLTWH(0, 170, 390, 52),
    row: _found(pictureOf, '5 albums · 7 singles'),
    words: const {
      'Mira Velde': Offset(68, 178),
      '5 albums · 7 singles': Offset(68, 197),
    },
    cover: const Rect.fromLTWH(17, 177, 38, 38),
    rule: null,
  ),
];

/// The approved page has '>' in the place of '...', which needs more room, so
/// the actions stand further to the left. It draws them 26 pixels high, and
/// every other approved row 30, which they are here.
List<DrawnCollectionRow> _foundOnWide(PictureOf pictureOf) => [
  (
    at: const Rect.fromLTWH(56, 234, 384, 60),
    row: _found(pictureOf, '5 albums · 7 singles · 56 tracks'),
    words: const {
      'Mira Velde': Offset(124, 249),
      '5 albums · 7 singles · 56 tracks': Offset(124, 268),
    },
    cover: const Rect.fromLTWH(67, 247, 38, 38),
    rule: null,
  ),
];

/// Title, artist, year, number of tracks, when it was added, where that stands
/// on the wide page, and the picture.
const _albums = <(String, String, int, int, String, double, SamplePicture)>[
  ('White Room', 'Mira Velde', 2025, 11, 'today', 1045, .whiteRoom),
  ('Signal Fires', 'Halcyon Pier', 2025, 10, 'yesterday', 1009, .signalFires),
  (
    'Long Division',
    'The Quiet Engines',
    2021,
    11,
    'Friday',
    810,
    .longDivision,
  ),
  ('Two Lamps', 'Lantern Coast', 2020, 11, 'last week', 1009, .twoLamps),
  (
    'Weather Report',
    'Tessel Grey',
    2023,
    10,
    '2 weeks ago',
    991,
    .weatherReport,
  ),
  ('Ferry Songs', 'Oda Brink', 2022, 11, '3 weeks ago', 991, .ferrySongs),
  ('Grey Weather', 'Tessel Grey', 2025, 6, '3 weeks ago', 991, .greyWeather),
  (
    'Northbound Light',
    'Tessel Grey',
    2024,
    8,
    'last month',
    1000,
    .northboundLight,
  ),
];

/// How wide a letter of the second line is.
const _letter = 8.0;
const _betweenFacts = 5;

List<DrawnCollectionRow> _addedOnCompact(PictureOf pictureOf) => [
  for (final (index, (title, artist, _, _, added, _, picture))
      in _albums.indexed)
    if (246.0 + 52 * index case final top)
      (
        at: Rect.fromLTWH(0, top, 390, 52),
        row: AlbumRow(
          id: 'album-$index',
          cover: pictureOf(picture),
          title: title,
          facts: [artist],
          detail: added,
          actions: _actions(),
          onTap: _ignore,
          onLongPress: _ignoreMenu,
          onMore: _ignoreMenu,
        ),
        words: {
          title: Offset(68, top + 7),
          artist: Offset(68, top + 28),
          added: Offset(
            68 + _letter * (artist.length + _betweenFacts),
            top + 28,
          ),
          '...': Offset(338.5, top + 17),
        },
        cover: Rect.fromLTWH(16, top + 6, 40, 40),
        rule: null,
      ),
];

List<DrawnCollectionRow> _addedOnWide(PictureOf pictureOf) => [
  for (final (index, (title, artist, year, tracks, added, addedAt, picture))
      in _albums.indexed)
    if (246.0 + 52 * index case final top)
      (
        at: Rect.fromLTWH(42, top, 1180, 52),
        row: AlbumRow(
          id: 'album-$index',
          cover: pictureOf(picture),
          title: title,
          facts: [artist, '$year', '$tracks tracks'],
          detail: 'Added $added',
          ruled: true,
          actions: _actions(),
          onTap: _ignore,
          onLongPress: _ignoreMenu,
          onRightClick: _ignoreMenu,
          onMore: _ignoreMenu,
        ),
        words: {
          title: Offset(102, top + 7),
          artist: Offset(102, top + 28),
          '$tracks tracks': Offset(
            102 + _letter * (artist.length + 4 + 2 * _betweenFacts),
            top + 28,
          ),
          'Added $added': Offset(addedAt, top + 17),
          if (index == 2) ...{
            'PLAY NEXT': Offset(940.6, top + 17),
            'QUEUE': Offset(1082, top + 17),
          },
          '...': Offset(1170, top + 17),
        },
        cover: Rect.fromLTWH(50, top + 6, 40, 40),
        rule: Offset(102, top + 54),
      ),
];
