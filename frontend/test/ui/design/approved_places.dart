import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/mouse.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';

/// A part and where an approved page has it.
typedef PlacedPart = ({Rect at, Widget part});

/// [part] at the top of [at] and as wide, but as high as it likes to be.
PlacedPart atOwnHeight(Rect at, Widget part) => (
  at: at,
  part: OverflowBox(
    alignment: Alignment.topLeft,
    minHeight: 0,
    maxHeight: double.infinity,
    child: part,
  ),
);

/// How far a letter may stand from its approved place. The approved pages set
/// the same sign in sizes up to one and a half pixels apart.
const approvedLetterTolerance = 3.0;

/// The times the frames of an approved page that moves are drawn at, by the
/// name of the picture.
const approvedFrameTimes = {
  't00': Duration.zero,
  't13': Duration(milliseconds: 1300),
  't26': Duration(milliseconds: 2600),
  't39': Duration(milliseconds: 3900),
};

/// The themes a page was approved in, by name.
Map<String, OsmlTokens> approvedThemes({required bool isApprovedInLight}) => {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries)
    if (tokens != OsmlTokens.light || isApprovedInLight) theme: tokens,
};

/// Registers a test for each of [themes] that draws [parts] on [ground], each
/// at the place that [placeOf] tells, and hands every one of them as it is
/// shown to [expectAsApproved]. From [barTop] down the page has the ground of a
/// bar. A mouse stands at [mouse].
///
/// Each test is called what [nameIn] says for its theme. The pictures are named
/// for [page] and the theme as [captureRenders] does.
void testApprovedPlaces<P>(
  String Function(String theme) nameIn, {
  required String page,
  required Size screen,
  required List<P> parts,
  required PlacedPart Function(P part) placeOf,
  required void Function(WidgetTester tester, Finder shown, P part)
  expectAsApproved,
  OsmlColor ground = .background,
  double? barTop,
  Offset? mouse,
  Map<String, OsmlTokens> themes = osmlThemes,
}) {
  for (final MapEntry(key: theme, value: tokens) in themes.entries) {
    testWidgets(nameIn(theme), (tester) async {
      await captureRenders(
        tester,
        page: page,
        state: theme,
        widths: [screen.width],
        height: screen.height,
        builder: (_) => osmlApp(
          tokens,
          _ApprovedPlaces(
            [for (final part in parts) placeOf(part)],
            ground: ground,
            barTop: barTop,
          ),
        ),
        beforeCapture: (tester) async {
          await tester.pump();
          if (mouse == null) return;
          final pointer = await mouseAt(tester, mouse);
          addTearDown(pointer.removePointer);
          await tester.pump();
        },
      );

      expect(tester.takeException(), isNull);
      for (final (index, part) in parts.indexed) {
        expectAsApproved(tester, find.byKey(ValueKey(index)), part);
      }
    });
  }
}

/// The [parts] on [ground], each at its place and with its index as the key.
class _ApprovedPlaces extends StatelessWidget {
  const _ApprovedPlaces(this.parts, {required this.ground, this.barTop});

  final List<PlacedPart> parts;
  final OsmlColor ground;
  final double? barTop;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.osml.color(ground),
    child: OsmlLayoutBuilder(
      builder: (_, _) => Stack(
        children: [
          if (barTop case final top?)
            Positioned.fill(
              top: top,
              child: ColoredBox(color: context.osml.color(.panel)),
            ),
          for (final (index, (:at, :part)) in parts.indexed)
            Positioned.fromRect(key: ValueKey(index), rect: at, child: part),
        ],
      ),
    ),
  );
}
