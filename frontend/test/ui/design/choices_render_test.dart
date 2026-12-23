import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/choice_list.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/tab_strip.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/pressables.dart';
import '../../helpers/render_capture.dart';
import 'approved_choices.dart';
import 'approved_places.dart';
import 'approved_screens.dart';
import 'choosing.dart';
import 'print_piece.dart';

void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _stripSheetTests();
  _listSheetTests();
}

void _approvedTests() {
  for (final page in approvedChoices) {
    testApprovedPlaces(
      (theme) =>
          'what the ${page.name} page at ${page.screen.width.round()} lets a '
          'user choose from stands where the approved one does, $theme',
      page: 'choices_${page.name}',
      screen: page.screen,
      parts: [page],
      placeOf: (page) => (at: page.at, part: page.part),
      expectAsApproved: _expectAsApproved,
      ground: page.ground,
      themes: approvedThemes(isApprovedInLight: page.isApprovedInLight),
    );
  }
}

void _expectAsApproved(WidgetTester tester, Finder shown, DrawnChoices page) {
  final places = placesOn(tester.element(shown));
  final targets = {
    for (final target in places['targets']! as List<Object>)
      if (target case {
        'name': final String name,
        'rect': final List<double> at,
      })
        name: Rect.fromLTWH(at[0], at[1], at[2], at[3]).shift(page.at.topLeft),
  };
  expect(targets.keys, page.targets.keys);
  for (final MapEntry(key: name, value: approved) in page.targets.entries) {
    expect(
      targets[name],
      rectMoreOrLessEquals(approved, epsilon: 0.5),
      reason: name,
    );
  }

  final lines = linesOf(tester, shown);
  expect([
    for (final line in lines) line.text,
  ], unorderedEquals([for (final (text, _, _) in page.lines) text]));
  for (final (text, left, middle) in page.lines) {
    final line = lines.singleWhere((line) => line.text == text).rect;
    expect(page.at.left + line.left, closeTo(left, 1), reason: text);
    expect(page.at.top + line.center.dy, closeTo(middle, 1.5), reason: text);
  }

  _expectSlab(tester, page.slab);
}

void _expectSlab(WidgetTester tester, Rect? approved) {
  final slab = find.byType(Slab);
  if (approved == null) {
    expect(slab, findsNothing);
    return;
  }
  expect(
    tester.getCenter(slab),
    offsetMoreOrLessEquals(approved.center, epsilon: 1),
  );
  expect(tester.getSize(slab), within<Size>(distance: 1, from: approved.size));
  // A slab lower than a button is turned by one and a half degrees.
  final rise = tester.getTopLeft(slab).dy - tester.getTopRight(slab).dy;
  expect(rise, closeTo(approved.height < 44 ? approved.width * 0.026 : 0, 0.3));
}

const _tabs = ['Artists', 'Albums', 'Singles', 'Tracks'];
const _labelsOf = {
  TabStripLook.plain: _tabs,
  TabStripLook.framed: ['Day', 'Week', 'Month', 'Year', 'All time'],
};

/// Strips of one [look] below each other: the first, which the keyboard comes
/// to, one with counts, one that is too narrow for its tabs and one with a
/// single tab.
class _StripSheet extends StatelessWidget {
  const _StripSheet(this.look);

  final TabStripLook look;

  @override
  Widget build(BuildContext context) {
    final labels = _labelsOf[look]!;
    return OsmlLayoutBuilder(
      builder: (_, _) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 28,
          children: [
            _strip('resting', labels, chosen: labels[2]),
            _strip(
              'with counts',
              _tabs,
              counts: const {'Albums': 3, 'Tracks': 4},
              chosen: 'Albums',
            ),
            SizedBox(
              width: 260,
              child: _strip('scrolled', labels, chosen: labels.last),
            ),
            _strip('one tab', labels.sublist(0, 1), chosen: labels.first),
          ],
        ),
      ),
    );
  }

  Widget _strip(
    String name,
    List<String> labels, {
    required String chosen,
    Map<String, int> counts = const {},
  }) => TabStrip<String>(
    key: ValueKey(name),
    look: look,
    margin: 14,
    tabs: [
      for (final label in labels)
        StripTab(label, label: label, count: counts[label]),
    ],
    chosen: chosen,
    onChosen: (_) {},
  );
}

void _stripSheetTests() {
  for (final look in TabStripLook.values) {
    for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
      testWidgets('${look.name} strips with the focus, with counts, scrolled '
          'sideways and with one tab, $theme', (tester) async {
        for (final screen in const [compact, wide]) {
          await captureRenders(
            tester,
            page: 'tab_strip_${look.name}',
            state: theme,
            widths: [screen.width],
            height: screen.height,
            textScales: const [1, 1.3],
            builder: (_) => osmlApp(tokens, _StripSheet(look)),
            beforeCapture: (tester) => _focusSecondTab(tester, look),
          );
        }
      });
    }
  }
}

/// Moves the focus to the second tab of the first strip, and looks at the
/// others.
Future<void> _focusSecondTab(WidgetTester tester, TabStripLook look) async {
  await tester.pump();
  await pressKey(tester, LogicalKeyboardKey.tab);
  await pressKey(tester, LogicalKeyboardKey.arrowRight);
  await tester.pumpAndSettle();

  expect(tester.takeException(), isNull);
  expect(focusedLabel(tester), _labelsOf[look]![1]);
  final scrolled = find.byKey(const ValueKey('scrolled'));
  final chosen = find.descendant(
    of: scrolled,
    matching: targetNamed(_labelsOf[look]!.last),
  );
  expect(tester.getRect(chosen).left, greaterThanOrEqualTo(0));
  expect(tester.getRect(chosen).right, lessThanOrEqualTo(260));
}

/// A choice that is chosen, one with a mark, one that has the focus and two
/// that are disabled.
Widget _choiceSheet() => Align(
  alignment: Alignment.topCenter,
  child: Padding(
    padding: const EdgeInsets.only(top: 30),
    child: SizedBox(
      width: 290,
      child: ChoiceList<int>(
        choices: const [
          Choice(
            0,
            title: 'Original',
            detail: 'As is · 430 MB an hour',
            disabledBecause: 'Unavailable while offline.',
          ),
          Choice(320, title: '320 kbps', detail: 'AAC · 144 MB an hour'),
          Choice(
            256,
            title: '256 kbps',
            detail: 'AAC · 115 MB an hour',
            mark: 'In use',
          ),
          Choice(
            192,
            title: '192 kbps',
            detail: 'AAC · 86 MB an hour',
            mark: 'Default',
          ),
          Choice(
            128,
            title: '128 kbps',
            detail: 'AAC · 58 MB an hour',
            mark: 'Lowest',
            disabledBecause: 'The server does not offer it.',
          ),
        ],
        chosen: 256,
        onChosen: (_) {},
      ),
    ),
  ),
);

void _listSheetTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('a list with a chosen, a marked, a focused and two disabled '
        'choices, $theme', (tester) async {
      await captureRenders(
        tester,
        page: 'choice_list',
        state: theme,
        widths: const [390],
        textScales: const [1, 1.3],
        builder: (_) => osmlApp(
          tokens,
          ColoredBox(color: tokens.color(.panelAlt), child: _choiceSheet()),
        ),
        beforeCapture: (tester) async {
          await tester.pump();
          await pressKey(tester, LogicalKeyboardKey.tab);

          expect(tester.takeException(), isNull);
          expect(focusedLabel(tester), '320 kbps\nAAC · 144 MB an hour');
          final list = tester.getRect(find.byType(ChoiceList<int>));
          expect(list.bottom, lessThanOrEqualTo(844));
        },
      );
    });
  }
}
