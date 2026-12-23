import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/cover.dart' show CoverShape;

import '../design/covered_page_sample.dart' show SamplePicture;

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// A cover where an approved page has it. [label] is the middle of the word
/// 'Playing' on it, null for one without the word.
typedef DrawnItemCover = ({
  Rect at,
  SamplePicture picture,
  CoverShape shape,
  bool isPlaying,
  Offset? label,
});

typedef DrawnItemCovers = ({
  String page,
  Size screen,
  bool isApprovedInLight,
  List<DrawnItemCover> covers,
});

final approvedItemCovers = <DrawnItemCovers>[
  (
    page: 'albums',
    screen: _compact,
    isApprovedInLight: true,
    covers: [
      ..._line(const Offset(22, 280), 166, 180, const [
        .whiteRoom,
        .lanternCoast,
      ]),
      ..._line(const Offset(22, 513), 166, 180, const [
        .paperOrchard,
        .signalDrift,
      ]),
    ],
  ),
  (
    page: 'albums',
    screen: _wide,
    isApprovedInLight: true,
    covers: [
      ..._line(const Offset(46, 190), 140, 163, const [
        .whiteRoom,
        .lanternCoast,
        .paperOrchard,
        .signalDrift,
        .quietHours,
      ]),
      ..._line(const Offset(46, 392), 140, 163, const [
        .cinderRoad,
        .saltAndSignal,
        .paperHearts,
        .lowTideHymns,
        .lanternCoast,
      ]),
    ],
  ),
  (
    page: 'artist_albums',
    screen: _compact,
    isApprovedInLight: false,
    covers: [
      ..._line(const Offset(22, 206), 166, 180, const [
        .saltAndSignal,
        .paperHearts,
      ], label: const Offset(54, 362)),
      ..._line(const Offset(22, 439), 166, 180, const [
        .quietHours,
        .glassHarbour,
      ]),
    ],
  ),
  (
    page: 'artist_albums',
    screen: _wide,
    isApprovedInLight: false,
    covers: _line(const Offset(56, 282), 206, 234, const [
      .saltAndSignal,
      .paperHearts,
      .quietHours,
      .glassHarbour,
      .whiteRoom,
    ], label: const Offset(88, 478)),
  ),
  (
    page: 'recents',
    screen: _compact,
    isApprovedInLight: false,
    covers: [
      ..._artists(const Offset(31.5, 242), 87, 4),
      ..._line(const Offset(16, 402), 108, 124, const [
        .saltAndSignal,
        .whiteRoom,
        .lanternCoast,
      ], label: const Offset(48, 419)),
    ],
  ),
  (
    page: 'recents',
    screen: _wide,
    isApprovedInLight: false,
    covers: [
      ..._artists(const Offset(763.2, 228), 94.4, 5),
      // Too small for the label.
      for (final (index, cover) in _line(
        const Offset(744, 380),
        84,
        94.4,
        const [
          .saltAndSignal,
          .whiteRoom,
          .lanternCoast,
          .paperOrchard,
          .signalDrift,
        ],
      ).indexed)
        (
          at: cover.at,
          picture: cover.picture,
          shape: cover.shape,
          isPlaying: index == 0,
          label: null,
        ),
    ],
  ),
];

/// Album covers side by side from [first] on, each of [size] pixels. The first
/// one is playing where there is a [label].
List<DrawnItemCover> _line(
  Offset first,
  double size,
  double pitch,
  List<SamplePicture> pictures, {
  Offset? label,
}) => [
  for (final (index, picture) in pictures.indexed)
    (
      at: first.translate(pitch * index, 0) & Size.square(size),
      picture: picture,
      shape: .square,
      isPlaying: index == 0 && label != null,
      label: index == 0 ? label : null,
    ),
];

List<DrawnItemCover> _artists(Offset first, double pitch, int count) => [
  for (final (index, picture) in const <SamplePicture>[
    .quietHours,
    .lanternCoast,
    .cinderRoad,
    .lowTideHymns,
    .signalDrift,
  ].take(count).indexed)
    (
      at: first.translate(pitch * index, 0) & const Size.square(56),
      picture: picture,
      shape: .round,
      isPlaying: false,
      label: null,
    ),
];
