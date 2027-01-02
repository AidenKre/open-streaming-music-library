import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import 'recently_played_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _placeTests();
}

/// All that is drawn or can be pressed on the page, each with its place.
List<String> _drawn(WidgetTester tester) {
  final page = find.byType(PageTemplate);
  String placed(String what, Rect rect) => [
    what,
    for (final side in [rect.left, rect.top, rect.width, rect.height])
      side.toStringAsFixed(1),
  ].join(' ');
  return [
    for (final (:text, :rect) in linesOf(tester, page)) placed(text, rect),
    for (final (:name, :rect) in targetsOf(tester, page)) placed(name, rect),
  ];
}

/// [spec] with nothing in the place of its refresh button.
PageSpec _withoutRefresh(PageSpec spec) => PageSpec(
  title: spec.title,
  exit: spec.exit,
  headerButtons: spec.headerButtons,
  showsBell: spec.showsBell,
  actions: spec.actions,
  tools: spec.tools,
  slimHead: spec.slimHead,
  listValue: spec.listValue,
  awaitsList: spec.awaitsList,
  body: spec.body,
);

void _placeTests() {
  for (final (place, title, name) in [
    (overview, 'RECENTLY PLAYED', 'the short sections'),
    (fullListOf(MediaKind.artists), 'ARTISTS', 'all artists'),
    (fullListOf(MediaKind.albums), 'ALBUMS', 'all albums'),
    (fullListOf(MediaKind.singles), 'SINGLES', 'all singles'),
    (fullListOf(MediaKind.tracks), 'TRACKS', 'all tracks'),
  ]) {
    testWidgets('on the page of $name the refresh button stands right after '
        'the title and moves nothing', (tester) async {
      for (final window in [compactWindow, wideWindow]) {
        await showPlayed(
          tester,
          place,
          playedState([for (final kind in place.kinds) playedList(kind)]),
          window: window,
        );
        final page = find.byType(PageTemplate);
        final heading = linesOf(
          tester,
          page,
        ).firstWhere((line) => line.text == title).rect;
        final refresh = tester.getRect(find.byType(RefreshButton));
        expect(
          refresh.left,
          inInclusiveRange(heading.right, heading.right + 30),
        );
        expect(refresh.top, lessThan(heading.bottom));
        expect(refresh.bottom, greaterThan(heading.top));

        final whole = _drawn(tester);
        final spec = _withoutRefresh(tester.widget<PageTemplate>(page).spec);
        await showOnPlayedStage(tester, PageTemplate(spec), window: window);
        expect(find.byType(RefreshButton), findsNothing);
        final rest = _drawn(tester);

        expect(rest, isNotEmpty);
        expect(whole, containsAll(rest));
        expect(
          whole.where((part) => !rest.contains(part)),
          unorderedEquals([startsWith('button Refresh'), startsWith('<~>')]),
          reason: '$window',
        );
      }
    });
  }
}
