import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/album_row.dart';
import 'package:frontend/ui/common/artist_row.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/osml_app.dart';
import '../../helpers/painted_pixels.dart';
import '../design/print_piece.dart';

/// A screen with a row on it: over the whole width of a compact one, in a
/// column of a wide one.
enum RowScreen {
  compact(Size(390, 844), left: 0, width: 390),
  wide(Size(1280, 800), left: 464, width: 758);

  const RowScreen(this.size, {required this.left, required this.width});

  final Size size;
  final double left;
  final double width;
}

/// All that rows report, in order, and the places they give with it.
class RowReports {
  final all = <String>[];
  final anchors = <Rect>[];

  void tap(String id) => all.add('tap $id');

  void download(String id) => all.add('download $id');

  void play(String id) => all.add('play $id');

  void shuffle(String id) => all.add('shuffle $id');

  void longPress(String id, Rect anchor) => _menu('long press $id', anchor);

  void rightClick(String id, Rect anchor) => _menu('right-click $id', anchor);

  void more(String id, Rect anchor) => _menu('more $id', anchor);

  void _menu(String report, Rect anchor) {
    all.add(report);
    anchors.add(anchor);
  }

  RowAction action(String label, {OsmlSign? sign, bool enabled = true}) =>
      RowAction(
        label: label,
        sign: sign,
        enabled: enabled,
        onTap: () => all.add(label),
      );
}

/// The row of a track, an album or an artist.
final shownRow = find.byWidgetPredicate(
  (part) => part is TrackRow || part is AlbumRow || part is ArtistRow,
);

const _screenKey = ValueKey('the screen of a row');

/// Shows [row] with its top edge at [top] and as high as it likes to be, or
/// puts it in the place of the one shown before. Null takes that one away.
Future<void> showRow(
  WidgetTester tester,
  Widget? row, {
  RowScreen screen = .wide,
  double top = 120,
  bool motion = false,
}) async {
  tester.view.physicalSize = screen.size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    osmlApp(
      OsmlTokens.dark,
      RepaintBoundary(
        key: _screenKey,
        child: ColoredBox(
          color: OsmlTokens.dark.color(.background),
          child: OsmlMotion(
            allowed: motion,
            child: OsmlLayoutBuilder(
              builder: (_, _) => Stack(
                children: [
                  if (row != null)
                    Positioned(
                      left: screen.left,
                      top: top,
                      width: screen.width,
                      child: row,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Shows [row] in a column [width] pixels wide on a screen of [screenWidth].
Future<void> showRowIn(
  WidgetTester tester,
  Widget row, {
  required double width,
  required double screenWidth,
}) async {
  tester.view.physicalSize = Size(screenWidth, 400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    osmlApp(
      OsmlTokens.dark,
      OsmlLayoutBuilder(
        builder: (_, _) => Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: row),
        ),
      ),
    ),
  );
}

Rect rowPlace(WidgetTester tester) => tester.getRect(shownRow);

/// The pixels of the whole screen, in its logical pixels.
Future<PaintedPixels> paintedScreen(WidgetTester tester) =>
    PaintedPixels.of(tester, find.byKey(_screenKey));

/// How much stands out from the page in the middle of a row that has nothing
/// typed there.
Future<double> groundOfRow(WidgetTester tester) async {
  final pixels = await paintedScreen(tester);
  return pixels.inkOn(
    OsmlTokens.dark.color(.background),
    Rect.fromCenter(center: rowPlace(tester).center, width: 60, height: 8),
  );
}

/// All that [row], or else the only row on the screen, has typed: line by line,
/// each from the left, with one space between two words.
String typedOnRow(WidgetTester tester, {Finder? row}) {
  final parts = linesOf(tester, row ?? shownRow)
    ..sort((a, b) => a.rect.center.dy.compareTo(b.rect.center.dy));
  final lines = <List<({String text, Rect rect})>>[];
  for (final part in parts) {
    final last = lines.lastOrNull?.last.rect.center.dy;
    if (last != null && part.rect.center.dy - last < 5) {
      lines.last.add(part);
    } else {
      lines.add([part]);
    }
  }
  return [
    for (final line in lines)
      ...(line..sort((a, b) => a.rect.left.compareTo(b.rect.left))).map(
        (part) => part.text,
      ),
  ].join(' ').replaceAll(RegExp(r'\s+'), ' ');
}

/// Where [words] are typed on the screen, on [row] or else on the only row. All
/// letters are equally wide.
Rect placeOf(WidgetTester tester, String words, {Finder? row}) {
  final part = row ?? shownRow;
  final lines = linesOf(tester, part);
  final line =
      lines.where((line) => line.text == words).firstOrNull ??
      lines.where((line) => line.text.contains(words)).firstOrNull ??
      (throw TestFailure(
        '"$words" is not typed in one piece on '
        '"${typedOnRow(tester, row: row)}"',
      ));
  final (:text, :rect) = line;
  final letter = rect.width / text.length;
  return Rect.fromLTWH(
    rect.left + text.indexOf(words) * letter,
    rect.top,
    words.length * letter,
    rect.height,
  ).shift(tester.getTopLeft(part));
}

Future<void> tapWords(WidgetTester tester, String words) async {
  await tester.tapAt(placeOf(tester, words).center);
  await tester.pump();
}

Future<void> rightClickAt(WidgetTester tester, Offset place) async {
  final mouse = await tester.startGesture(
    place,
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await mouse.up();
  await mouse.removePointer();
  await tester.pump();
}

/// Takes the keyboard focus away from everything on the screen.
Future<void> dropFocus(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
}

const _moreActions = CustomSemanticsAction(label: 'More actions');

/// What a screen reader has for the row called [title]. It comes to a row
/// before it comes to the buttons in it.
SemanticsData spokenRow(WidgetTester tester, String title) =>
    _nodeOf(tester, title).getSemanticsData();

SemanticsNode _nodeOf(WidgetTester tester, String title) => tester.semantics
    .simulatedAccessibilityTraversal()
    .firstWhere((node) => node.getSemanticsData().label.contains(title));

bool offersMoreActions(SemanticsData spoken) =>
    spoken.customSemanticsActionIds?.contains(
      CustomSemanticsAction.getIdentifier(_moreActions),
    ) ??
    false;

/// Presses the row called [title] with a screen reader, where that can be done.
void tapSpokenRow(WidgetTester tester, String title) {
  final node = _nodeOf(tester, title);
  if (!node.getSemanticsData().hasAction(SemanticsAction.tap)) return;
  tester.semantics.tap(find.semantics.byPredicate((other) => other == node));
}

void askSpokenRowForMoreActions(WidgetTester tester, String title) {
  final node = _nodeOf(tester, title);
  tester.semantics.customAction(
    find.semantics.byPredicate((other) => other == node),
    _moreActions,
  );
}
