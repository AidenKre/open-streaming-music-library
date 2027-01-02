import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import 'artist_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _overviewTests();
  _fullListTests();
}

/// All that is drawn or can be pressed in [part], each with its place.
List<String> _drawnIn(WidgetTester tester, Finder part) {
  String placed(String what, Rect rect) => [
    what,
    for (final side in [rect.left, rect.top, rect.width, rect.height])
      side.toStringAsFixed(1),
  ].join(' ');
  return [
    for (final (:text, :rect) in linesOf(tester, part)) placed(text, rect),
    for (final (:name, :rect) in targetsOf(tester, part)) placed(name, rect),
  ];
}

/// Checks that [whole] is [rest] and the refresh button.
void _expectOnlyRefreshMore(List<String> whole, List<String> rest) {
  expect(rest, isNotEmpty);
  expect(whole, containsAll(rest));
  expect(
    whole.where((part) => !rest.contains(part)),
    unorderedEquals([startsWith('button Refresh'), startsWith('<~>')]),
  );
}

void _overviewTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('on the overview the refresh button stands right of Shuffle '
        'and moves nothing, ${window.width} wide', (tester) async {
      await showArtist(tester, artistState(), window: window);
      final [shuffle] = buttonsOfPage(tester, 'Shuffle artist');
      final [refresh] = buttonsOfPage(tester, 'Refresh');
      expect(refresh.left, inInclusiveRange(shuffle.right, shuffle.right + 20));
      expect(refresh.center.dy, closeTo(shuffle.center.dy, 0.1));

      final part = find.byType(PlayShuffleRow);
      final whole = _drawnIn(tester, part);
      final height = tester.getSize(part).height;
      final row = tester.widget<PlayShuffleRow>(part);
      final room = tester.renderObject<RenderBox>(part).constraints.maxWidth;
      await showOnArtistStage(
        tester,
        OsmlLayoutBuilder(
          builder: (_, _) => Align(
            alignment: .topLeft,
            child: SizedBox(
              width: room,
              child: PlayShuffleRow(
                size: row.size,
                playLabel: row.playLabel,
                shuffleLabel: row.shuffleLabel,
                onPlay: row.onPlay,
                onShuffle: row.onShuffle,
              ),
            ),
          ),
        ),
        window: window,
      );
      // All below the row keeps its place, for that is as high without it.
      expect(tester.getSize(part).height, height);
      _expectOnlyRefreshMore(whole, _drawnIn(tester, part));
    });
  }
}

/// [spec] with nothing in the place of its refresh button.
PageSpec _withoutRefresh(PageSpec spec) => PageSpec(
  title: spec.title,
  exit: spec.exit,
  onBack: spec.onBack,
  slimHead: spec.slimHead,
  listValue: spec.listValue,
  body: spec.body,
);

void _fullListTests() {
  for (final (section, window) in [
    for (final section in ArtistSection.values)
      for (final window in [compactWindow, wideWindow]) (section, window),
  ]) {
    testWidgets('in the full list of ${section.name} the refresh button stands '
        'right after the title and moves nothing, ${window.width} wide', (
      tester,
    ) async {
      await showArtist(
        tester,
        artistState(content: fullList(section)),
        window: window,
      );
      final [title, ...] = linesOfPage(tester, section.name.toUpperCase());
      final [refresh] = buttonsOfPage(tester, 'Refresh');
      expect(refresh.left, inInclusiveRange(title.right, title.right + 30));
      expect(refresh.top, lessThan(title.bottom));
      expect(refresh.bottom, greaterThan(title.top));

      final page = find.byType(PageTemplate);
      final whole = _drawnIn(tester, page);
      final spec = _withoutRefresh(tester.widget<PageTemplate>(page).spec);
      await showOnArtistStage(tester, PageTemplate(spec), window: window);
      expect(find.byType(RefreshButton), findsNothing);
      _expectOnlyRefreshMore(whole, _drawnIn(tester, page));
    });
  }
}
