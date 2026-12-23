import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/cover.dart';

import '../design/covered_page_sample.dart' show SamplePicture;
import 'cover_stage.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// A cover, where it stands, and what is to be seen of it.
typedef DrawnCover = ({Rect at, Cover cover, CoverLook look});

/// The covers of an approved page. [words] are the places the page has the
/// words 'No cover' at, each with the top left corner of its letters.
typedef DrawnCovers = ({
  String page,
  Size screen,
  List<DrawnCover> covers,
  List<Offset> words,
});

/// The id under which [picture] is loaded.
int coverIdOf(SamplePicture picture) => picture.index;

/// An id whose picture never arrives.
int _waitingId(int tile) => 100 + tile;

final approvedPictures = <DrawnCovers>[
  _pictures('albums', _compact, {
    .whiteRoom: const Rect.fromLTWH(22, 280, 166, 166),
  }),
  _pictures('albums', _wide, {
    .glassHarbour: const Rect.fromLTWH(372, 594, 140, 140),
    .cinderRoad: const Rect.fromLTWH(535, 594, 140, 140),
  }),
  _pictures('album', _compact, {
    .saltAndSignal: const Rect.fromLTWH(18, 58, 354, 354),
  }),
  _pictures('album', _wide, {
    .saltAndSignal: const Rect.fromLTWH(60, 136, 336, 336),
  }),
  _pictures('artists', _compact, {
    .lanternCoast: const Rect.fromLTWH(17, 355, 38, 38),
  }, shape: .round),
  _pictures('artists', _wide, {
    .lanternCoast: const Rect.fromLTWH(476, 214, 80, 80),
  }, shape: .round),
  _pictures('home', _compact, {
    .saltAndSignal: const Rect.fromLTWH(26, 146, 136, 136),
  }),
  _pictures('home', _wide, {
    .saltAndSignal: const Rect.fromLTWH(64, 100, 236, 236),
  }),
];

DrawnCovers _pictures(
  String page,
  Size screen,
  Map<SamplePicture, Rect> places, {
  CoverShape shape = .square,
}) => (
  page: page,
  screen: screen,
  covers: [
    for (final MapEntry(key: picture, value: at) in places.entries)
      (at: at, cover: Cover(coverIdOf(picture), shape: shape), look: .picture),
  ],
  words: const [],
);

final approvedPlaceholders = <DrawnCovers>[
  (
    page: 'missing',
    screen: _compact,
    covers: _missing(const Offset(22, 524), count: 3, size: 102, pitch: 124),
    words: const [Offset(37, 566), Offset(161, 566), Offset(285, 566)],
  ),
  (
    page: 'missing',
    screen: _wide,
    covers: _missing(const Offset(46, 500), count: 7, size: 150, pitch: 175),
    words: [
      for (var tile = 0; tile < 7; tile++) Offset(85.0 + 175 * tile, 566),
    ],
  ),
];

List<DrawnCover> _missing(
  Offset at, {
  required int count,
  required double size,
  required double pitch,
}) => [
  for (var tile = 0; tile < count; tile++)
    (
      at: at.translate(tile * pitch, 0) & Size.square(size),
      cover: Cover(null, seed: tile + 2),
      look: .placeholder,
    ),
];

/// The library while it loads, with the empty place in the player below.
final approvedLoading = <DrawnCovers>[
  (
    page: 'loading',
    screen: _compact,
    covers: [
      ..._loading(const Offset(22, 214), count: 3, size: 102, pitch: 124),
      _nothingPlays(const Rect.fromLTWH(16, 741.5, 40, 40), seed: 78),
    ],
    words: const [],
  ),
  (
    page: 'loading',
    screen: _wide,
    covers: [
      ..._loading(const Offset(46, 252), count: 7, size: 150, pitch: 175),
      _nothingPlays(const Rect.fromLTWH(42, 749, 40, 40), seed: 77),
    ],
    words: const [],
  ),
];

List<DrawnCover> _loading(
  Offset at, {
  required int count,
  required double size,
  required double pitch,
}) => [
  for (var tile = 0; tile < count; tile++)
    (
      at: at.translate(tile * pitch, 0) & Size.square(size),
      cover: Cover(_waitingId(tile), seed: tile),
      look: .shimmer,
    ),
];

DrawnCover _nothingPlays(Rect at, {required int seed}) =>
    (at: at, cover: Cover(null, seed: seed), look: .placeholder);

/// Every look in both shapes, and the placeholder in three sizes. No approved
/// page has them together.
final coverSheet = <DrawnCover>[
  (
    at: const Rect.fromLTWH(17, 20, 80, 80),
    cover: Cover(coverIdOf(.saltAndSignal)),
    look: .picture,
  ),
  (
    at: const Rect.fromLTWH(109, 20, 80, 80),
    cover: Cover(coverIdOf(.lanternCoast), shape: .round),
    look: .picture,
  ),
  (
    at: const Rect.fromLTWH(201, 20, 80, 80),
    cover: Cover(_waitingId(0)),
    look: .shimmer,
  ),
  (
    at: const Rect.fromLTWH(293, 20, 80, 80),
    cover: Cover(_waitingId(1), shape: .round, seed: 1),
    look: .shimmer,
  ),
  for (final (index, at) in const [
    Rect.fromLTWH(17, 130, 48, 48),
    Rect.fromLTWH(95, 130, 100, 100),
    Rect.fromLTWH(45, 260, 300, 300),
  ].indexed)
    (at: at, cover: Cover(null, seed: index), look: .placeholder),
];
