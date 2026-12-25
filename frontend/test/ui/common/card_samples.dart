import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/ui/common/artist_card.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/collection_words.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/tick_box.dart';

import '../../helpers/mouse.dart';
import '../design/print_piece.dart';
import 'track_row_stage.dart';

/// The cards of a grid: a [Card] of each kind, and the [ArtistCard] with its
/// frame. Each has a name of a sample, and a place on it without a text.
enum TileKind {
  track('Night Drive', facts: ['Mira Velde']),
  album('White Room', facts: ['Mira Velde']),
  artist('Mira Velde', facts: ['5 albums · 7 singles', '56 tracks']),
  framedArtist(
    'Mira Velde',
    facts: ['5 albums · 56 tracks', '202 min'],
    bare: Rect.fromLTWH(150, 97, 60, 8),
  );

  const TileKind(this.sampleName, {required this.facts, this.bare});

  final String sampleName;
  final List<String> facts;

  /// From the top left corner of the card; null for its middle.
  final Rect? bare;

  /// How wide an approved page has it.
  double widthOn(RowScreen screen) => switch (this) {
    .framedArtist => 376,
    .track || .album || .artist => screen == .wide ? 156 : 180,
  };
}

const tileCover = ValueKey('the cover of a card');

Key _albumCoverKey(int index) => ValueKey('album cover $index');

/// The small covers of [count] albums, which [stripOf] finds.
List<Widget> sampleAlbumCovers(int count) => [
  for (var index = 0; index < count; index++)
    SizedBox.expand(key: _albumCoverKey(index)),
];

/// Where the small covers in sight stand on the screen, by their index.
Map<int, Rect> stripOf(WidgetTester tester) => {
  for (var index = 0; index < 12; index++)
    for (final cover in find.byKey(_albumCoverKey(index)).evaluate())
      if (Visibility.of(cover))
        index: tester.getRect(find.byKey(_albumCoverKey(index))),
};

/// A card of [kind] with a menu and the actions 'Play next' and 'Queue'. Its id
/// is nowhere in its name.
Widget sampleTile(
  TileKind kind,
  RowReports reports, {
  String? name,
  List<String>? facts,
  Widget cover = const SizedBox.expand(key: tileCover),
  double? coverSize,
  List<Widget> albumCovers = const [],
  int? albumCount,
  bool isPlaying = false,
  CollectionDownload download = const CollectionNotDownloaded(),
  bool canPlay = true,
  TickBoxLook? tickBox,
  bool alwaysShowsMore = false,
  bool hasActions = true,
  bool hasPlay = false,
  bool hasPause = false,
  bool hasShuffle = false,
  bool hasMore = true,
}) {
  final actions = [
    if (hasActions) ...[
      reports.action('Play next'),
      reports.action('Queue', sign: .add),
    ],
  ];
  Card card(ItemKind itemKind) => Card(
    id: 'c9',
    kind: itemKind,
    cover: cover,
    coverSize: coverSize,
    title: name ?? kind.sampleName,
    factLines: facts ?? kind.facts,
    isPlaying: isPlaying,
    download: download,
    canPlay: canPlay,
    tickBox: tickBox,
    actions: actions,
    alwaysShowsMore: alwaysShowsMore,
    onTap: reports.tap,
    onPlay: hasPlay ? reports.play : null,
    onPause: hasPause ? reports.pause : null,
    onLongPress: reports.longPress,
    onRightClick: reports.rightClick,
    onMore: hasMore ? reports.more : null,
  );
  return switch (kind) {
    .track => card(.track),
    .album => card(.album),
    .artist => card(.artist),
    .framedArtist => ArtistCard(
      id: 'c9',
      cover: cover,
      name: name ?? kind.sampleName,
      factLines: facts ?? kind.facts,
      albumCovers: albumCovers,
      albumCount: albumCount,
      isPlaying: isPlaying,
      download: download,
      canPlay: canPlay,
      actions: actions,
      alwaysShowsMore: alwaysShowsMore,
      onTap: reports.tap,
      onPlay: hasPlay ? reports.play : null,
      onShuffle: hasShuffle ? reports.shuffle : null,
      onLongPress: reports.longPress,
      onRightClick: reports.rightClick,
      onMore: hasMore ? reports.more : null,
    ),
  };
}

/// Shows [tile], a card of [kind], as wide as a page of [screen] has it.
Future<void> showTile(
  WidgetTester tester,
  TileKind kind,
  Widget tile, {
  RowScreen screen = .wide,
}) => showRow(tester, tile, screen: screen, width: kind.widthOn(screen));

/// Where the button that is spoken as [label] takes a press on the only card,
/// from the top left corner of the screen.
Rect buttonOf(WidgetTester tester, String label) => targetsOf(tester, shownRow)
    .singleWhere((target) => target.name == 'button $label')
    .rect
    .shift(rowPlace(tester).topLeft);

/// Where the cover or the picture of the only card stands on the screen.
Rect coverPlace(WidgetTester tester) => tester.getRect(find.byType(ItemCover));

/// A mouse in the corner of the screen, where there is no card. It leaves with
/// the end of the test.
Future<TestGesture> hoverOverNothing(WidgetTester tester) async {
  final mouse = await mouseAt(tester, Offset.zero);
  addTearDown(mouse.removePointer);
  return mouse;
}
