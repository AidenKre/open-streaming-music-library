import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/ui/common/album_row.dart';
import 'package:frontend/ui/common/artist_row.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/tick_box.dart';

import 'track_row_stage.dart';

/// What a row that is no track shows, with a name of a sample.
enum RowKind {
  album('White Room'),
  artist('Mira Velde');

  const RowKind(this.sampleName);

  final String sampleName;
}

const threeOfTwelve = CollectionDownloading(counts: (saved: 3, total: 12));

const rowCover = ValueKey('the cover of a row');

/// A row of [kind] with every button there is, those of its [actions] first
/// 'Play next' and then 'Queue'. Its id is nowhere in its name.
Widget sampleRow(
  RowKind kind,
  RowReports reports, {
  String? name,
  List<String>? facts,
  Widget cover = const SizedBox.expand(key: rowCover),
  bool isPlaying = false,
  CollectionDownload download = const CollectionNotDownloaded(),
  bool canPlay = true,
  TickBoxLook? tickBox,
  bool ruled = false,
  bool alwaysShowsMore = true,
  bool hasPlay = true,
  bool hasShuffle = true,
  bool hasMore = true,
}) {
  final actions = [
    reports.action('Play next'),
    reports.action('Queue', sign: .add),
  ];
  return switch (kind) {
    .album => AlbumRow(
      id: 'c9',
      cover: cover,
      title: name ?? kind.sampleName,
      facts: facts ?? const ['Mira Velde', '2025', '11 tracks'],
      isPlaying: isPlaying,
      download: download,
      canPlay: canPlay,
      tickBox: tickBox,
      ruled: ruled,
      actions: actions,
      alwaysShowsMore: alwaysShowsMore,
      onTap: reports.tap,
      onLongPress: reports.longPress,
      onRightClick: reports.rightClick,
      onMore: hasMore ? reports.more : null,
    ),
    .artist => ArtistRow(
      id: 'c9',
      cover: cover,
      name: name ?? kind.sampleName,
      factLines: facts ?? const ['5 albums · 7 singles', '56 tracks · 202 min'],
      isPlaying: isPlaying,
      download: download,
      canPlay: canPlay,
      tickBox: tickBox,
      ruled: ruled,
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

Finder roundButton(String label) => find.byWidgetPredicate(
  (part) => part is RoundButton && part.label == label,
);

/// Where each button of the only row on the screen takes a press.
List<Rect> buttonPlaces(WidgetTester tester) {
  // The first one is the row itself.
  final targets = find
      .descendant(of: shownRow, matching: find.byType(Pressable))
      .evaluate()
      .skip(1);
  return [
    for (final target in targets)
      if (Visibility.of(target))
        tester.getRect(find.byElementPredicate((part) => part == target)),
  ];
}
