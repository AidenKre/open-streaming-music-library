import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import 'print_piece.dart';

const _seeAllText = 'See all >';
const _longTitle = 'Tracks you enjoyed, but have not played in two weeks';

final _section = find.byType(Section);

SeeAll _seeAll([VoidCallback? onTap]) =>
    (spokenLabel: 'See all recently played', onTap: onTap ?? () {});

/// The lines of the heading and the one of 'See all >', from the top left
/// corner of the section.
({List<({String text, Rect rect})> heading, Rect? seeAll}) _read(
  WidgetTester tester,
) {
  final lines = linesOf(tester, _section);
  return (
    heading: [
      for (final line in lines)
        if (line.text != _seeAllText) line,
    ],
    seeAll: [
      for (final line in lines)
        if (line.text == _seeAllText) line.rect,
    ].singleOrNull,
  );
}

double _middleOfRule(WidgetTester tester) =>
    tester.getCenter(find.byType(Rule)).dy - tester.getTopLeft(_section).dy;

void main() {
  setUpAll(loadAppFonts);

  _clippingTests();
  _placeTests();
  _noteTests();
  _stepTests();
  _inkTests();
  _pressTests();
  _screenReaderTests();
}

void _clippingTests() {
  final cases = [
    for (final heading in SectionHeading.values)
      for (final title in ['Recently played', _longTitle])
        for (final seeAll in [null, _seeAll()])
          for (final textScale in [1.3, 3.0])
            (Section(title, heading: heading, seeAll: seeAll), textScale),
  ];

  testWidgets('with the text at 130% and more a section grows with its '
      'heading and cuts none of it', (tester) async {
    for (final (section, textScale) in cases) {
      await pumpPiece(tester, section, width: 354, textScale: textScale);

      final reason =
          '${section.heading.name}, ${section.title}, '
          '${section.seeAll}, $textScale';
      expect(tester.takeException(), isNull, reason: reason);
      final (:heading, :seeAll) = _read(tester);
      expect(
        heading.map((line) => line.text).join(' '),
        section.title.toUpperCase(),
        reason: reason,
      );
      // Nine letters of 14.24 pixels, each 0.632 as wide, at 130%.
      expect(
        seeAll?.width,
        section.seeAll == null ? isNull : closeTo(105.3, 0.3),
        reason: reason,
      );

      // Above the rule, inside the section and clear of each other.
      final room = Rect.fromLTRB(-0.1, -0.1, 354.1, _middleOfRule(tester));
      final lines = [for (final line in heading) line.rect];
      for (final rect in [...lines, ?seeAll]) {
        expect(room.expandToInclude(rect), room, reason: reason);
      }
      expect(
        lines.where((line) => seeAll?.overlaps(line) ?? false),
        isEmpty,
        reason: reason,
      );
      expect(
        tester.getSize(_section).height,
        greaterThanOrEqualTo(room.bottom),
        reason: reason,
      );
    }
  });
}

void _placeTests() {
  testWidgets('a heading and the rule stand in the same place with and without '
      "'See all >', which ends at the right edge", (tester) async {
    for (final (heading, left) in [
      (SectionHeading.plain, 2.0),
      (SectionHeading.display, 0.0),
    ]) {
      for (final seeAll in [null, _seeAll()]) {
        await pumpPiece(
          tester,
          Section('Recently added', heading: heading, seeAll: seeAll),
          width: 354,
        );

        final reason = '${heading.name}, $seeAll';
        final shown = _read(tester);
        final letters = shown.heading.single.rect;
        expect(letters.left, closeTo(left, 0.2), reason: reason);
        expect(letters.center.dy, closeTo(24, 1), reason: reason);
        expect(_middleOfRule(tester), closeTo(40, 1), reason: reason);
        expect(tester.getSize(find.byType(Rule)).width, 354, reason: reason);
        expect(shown.seeAll == null, seeAll == null, reason: reason);
        if (shown.seeAll case final action?) {
          expect(action.right, closeTo(354, 0.2), reason: reason);
          expect(action.center.dy, closeTo(24, 1), reason: reason);
        }

        await pumpPiece(
          tester,
          Section(
            'Recently added',
            heading: heading,
            seeAll: seeAll,
            ruled: false,
          ),
          width: 354,
        );
        expect(find.byType(Rule), findsNothing, reason: reason);
        expect(_read(tester).heading.single.rect, letters, reason: reason);
      }
    }
  });
}

void _noteTests() {
  testWidgets('a note stands at the right end of the heading, and goes on in '
      'more lines beside it where there is too little room', (tester) async {
    await pumpPiece(
      tester,
      const Section('Downloaded, by album', note: 'Largest first'),
      width: 436,
    );
    final [heading, note] = linesOf(tester, _section);
    expect(
      (heading.text, note.text),
      ('DOWNLOADED, BY ALBUM', 'Largest first'),
    );
    expect(heading.rect.center.dy, closeTo(24, 1));
    expect(note.rect.right, closeTo(436, 0.3));
    expect(note.rect.center.dy, closeTo(24, 1));
    expect(_middleOfRule(tester), closeTo(40, 1));

    await pumpPiece(
      tester,
      const Section('Downloaded, by album', note: 'Largest first of them all'),
      width: 250,
      textScale: 1.3,
    );
    expect(tester.takeException(), isNull);
    expectLinesFit(tester, _section, name: 'the section');
  });
}

void _stepTests() {
  testWidgets('a display heading is larger on a wide page, also in a narrow '
      'column of it, and a plain one is not', (tester) async {
    for (final (heading, page, width) in [
      (SectionHeading.display, 390.0, 119.9),
      (SectionHeading.display, 999.0, 119.9),
      (SectionHeading.display, 1280.0, 146.5),
      (SectionHeading.plain, 390.0, 141.0),
      (SectionHeading.plain, 1280.0, 141.0),
    ]) {
      await pumpPiece(
        tester,
        OsmlLayoutBuilder(
          builder: (_, _) => SizedBox(
            width: 336,
            child: Section('Recently played', heading: heading),
          ),
        ),
        width: page,
      );

      expect(
        _read(tester).heading.single.rect.width,
        closeTo(width, 0.3),
        reason: '${heading.name} on $page',
      );
    }
  });

  testWidgets('a plain heading grows with the text, the room between its '
      'letters too', (tester) async {
    for (final (textScale, width) in [(1.0, 141.0), (1.3, 183.3)]) {
      await pumpPiece(
        tester,
        const Section('Recently played', heading: SectionHeading.plain),
        width: 354,
        textScale: textScale,
      );

      expect(
        _read(tester).heading.single.rect.width,
        closeTo(width, 0.3),
        reason: 'text at $textScale',
      );
    }
  });
}

void _inkTests() {
  Future<Painting> paint(
    WidgetTester tester,
    SeeAllInk ink,
    OsmlTokens tokens,
  ) async {
    await pumpPiece(
      tester,
      Section('Recently played', seeAll: _seeAll(), seeAllInk: ink),
      width: 354,
      tokens: tokens,
    );
    return paintingOf(tester);
  }

  testWidgets("'See all >' is painted in the ink that is asked for", (
    tester,
  ) async {
    for (final (SeeAllInk ink, InkTest shown, InkTest other) in [
      (.muted, whiteInk, blueInk),
      (.firstInk, blueInk, whiteInk),
    ]) {
      final painting = await paint(tester, ink, plainInks);

      final letters = _read(tester).seeAll!;
      final marks = painting.boundsOf(shown, within: letters);
      expect(marks, isNotNull, reason: ink.name);
      expect(marks!.width, greaterThan(70), reason: ink.name);
      expect(
        painting.boundsOf(other, within: letters),
        isNull,
        reason: ink.name,
      );
    }
  });

  testWidgets("'See all >' in the first ink is bolder than in the muted one, "
      'in the same place', (tester) async {
    // With both inks white only the weight tells them apart.
    final oneInk = OsmlTokens(
      color: (token) => token == .background
          ? const Color(0xFF000000)
          : const Color(0xFFFFFFFF),
    );

    Future<({double ink, Rect place})> measure(SeeAllInk ink) async {
      final painting = await paint(tester, ink, oneInk);
      final place = _read(tester).seeAll!;
      var total = 0.0;
      for (var y = place.top; y < place.bottom; y++) {
        for (var x = place.left; x < place.right; x++) {
          total += painting.colorAt(Offset(x, y)).r;
        }
      }
      return (ink: total, place: place);
    }

    final muted = await measure(.muted);
    final firstInk = await measure(.firstInk);

    expect(firstInk.place, muted.place);
    expect(firstInk.ink, greaterThan(muted.ink * 1.05));
  });
}

void _pressTests() {
  testWidgets("'See all >' reports a press up to 20 pixels above and below its "
      'letters, the heading none', (tester) async {
    for (final heading in SectionHeading.values) {
      var presses = 0;
      await pumpPiece(
        tester,
        Section(
          'Recently played',
          heading: heading,
          seeAll: _seeAll(() => presses++),
        ),
        width: 354,
      );
      final corner = tester.getTopLeft(_section);
      final shown = _read(tester);

      for (final aside in [-20.0, 0.0, 20.0]) {
        await tester.tapAt(corner + shown.seeAll!.center + Offset(0, aside));
      }
      expect(presses, 3, reason: heading.name);

      await tester.tapAt(corner + shown.heading.single.rect.center);
      expect(presses, 3, reason: heading.name);
    }
  });
}

void _screenReaderTests() {
  testWidgets('a screen reader reads the title as it is written, as a heading, '
      "and the action by its own label, as a button", (tester) async {
    final handle = tester.ensureSemantics();
    for (final heading in SectionHeading.values) {
      var presses = 0;
      await pumpPiece(
        tester,
        Section(
          'Recently played',
          heading: heading,
          seeAll: _seeAll(() => presses++),
        ),
        width: 354,
      );

      expect(tester.semantics.simulatedAccessibilityTraversal(), [
        isSemantics(label: 'Recently played', isHeader: true, isButton: false),
        isSemantics(
          label: 'See all recently played',
          isHeader: false,
          isButton: true,
          hasTapAction: true,
        ),
      ], reason: heading.name);
      tester.semantics.tap(find.semantics.byLabel('See all recently played'));
      expect(presses, 1, reason: heading.name);
    }
    handle.dispose();
  });
}
