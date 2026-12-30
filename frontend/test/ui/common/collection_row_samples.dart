import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/ui/common/album_row.dart';
import 'package:frontend/ui/common/artist_row.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/tick_box.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/mouse.dart';
import '../../helpers/pressables.dart';
import '../design/print_piece.dart';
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

/// Checks that each button is on the row and that no two take the same press.
void expectButtonsApart(
  WidgetTester tester, {
  required int count,
  String? reason,
}) {
  final places = buttonPlaces(tester);
  expect(places, hasLength(count), reason: reason);
  final row = rowPlace(tester).inflate(0.1);
  for (final (index, place) in places.indexed) {
    expect(row.expandToInclude(place), row, reason: reason);
    for (final other in places.skip(index + 1)) {
      expect(
        place.deflate(0.05).overlaps(other.deflate(0.05)),
        isFalse,
        reason: '$place and $other, $reason',
      );
    }
  }
}

/// A name of short words that fills any two lines.
final endlessName = List.filled(80, 'a').join(' ');

/// The lines of the [endlessName], where they stand on the screen.
List<Rect> linesOfEndlessName(WidgetTester tester) => [
  for (final (:text, :rect) in linesOf(tester, shownRow))
    if (RegExp(r'^[a ]+$').hasMatch(text)) rect.shift(rowPlace(tester).topLeft),
];

/// What the buttons read that come with a pointer, and '...'.
const rowButtons = ['PLAY NEXT', 'QUEUE', '...'];

/// Which of the [rowButtons] the row has typed.
List<String> typedButtons(WidgetTester tester) {
  final typed = typedOnRow(tester);
  return [
    for (final word in rowButtons)
      if (typed.contains(word)) word,
  ];
}

/// Brings a mouse over the [name] on the row. It leaves with the end of the
/// test.
Future<TestGesture> hoverOver(WidgetTester tester, String name) async {
  final mouse = await mouseAt(tester, placeOf(tester, name).center);
  addTearDown(mouse.removePointer);
  await tester.pump();
  return mouse;
}

/// How strongly the [name] on the row is typed.
Future<double> inkOf(WidgetTester tester, String name) async {
  final pixels = await paintedScreen(tester);
  return pixels.inkOn(
    OsmlTokens.dark.color(.background),
    placeOf(tester, name),
  );
}

/// Asks the row called [name] for its menu in every way there is, with
/// [rowMenuReports].
Future<void> askRowForMenu(WidgetTester tester, String name) async {
  final place = placeOf(tester, name).center;
  await tester.longPressAt(place);
  await rightClickAt(tester, place);
  await tapWords(tester, '...');
  askSpokenRowForMoreActions(tester, name);
  await pressKey(tester, LogicalKeyboardKey.tab);
  await pressKey(tester, LogicalKeyboardKey.contextMenu);
  await pressShiftF10(tester);
  await dropFocus(tester);
}

const rowMenuReports = [
  'long press c9',
  'right-click c9',
  'more c9',
  'long press c9',
  'right-click c9',
  'right-click c9',
];
