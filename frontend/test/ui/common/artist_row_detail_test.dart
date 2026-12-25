import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/artist_row.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/typed_parts.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _placeTests();
  _steadyTests();
  _actionTests();
}

ArtistRow _row(RowReports reports) => ArtistRow(
  id: 'c9',
  cover: const SizedBox.expand(key: rowCover),
  name: 'Oda Brink',
  detail: 'Added 3 weeks ago',
  actions: [
    reports.action('Play next'),
    reports.action('Queue', sign: .add),
  ],
  onTap: reports.tap,
  onMore: reports.more,
);

Rect _nameOf(WidgetTester tester) => tester.getRect(find.text('Oda Brink'));

Rect _detailOf(WidgetTester tester) =>
    tester.getRect(find.text('Added 3 weeks ago'));

void _placeTests() {
  testWidgets('what the page says of an artist stands at the right of a wide '
      'row and under the name on a compact one, and is spoken', (tester) async {
    await showRow(tester, _row(RowReports()), screen: .compact);
    final name = _nameOf(tester);
    final below = _detailOf(tester);
    expect(below.left, closeTo(name.left, 0.1));
    expect(below.top, greaterThanOrEqualTo(name.bottom));

    await showRow(tester, _row(RowReports()));
    expect(_detailOf(tester).left, greaterThan(rowPlace(tester).center.dx));
    expect(
      spokenLabels(tester),
      contains('Artist, Oda Brink, Added 3 weeks ago'),
    );
  });
}

void _steadyTests() {
  testWidgets('it is in the same line with and without the actions, also '
      'where they leave it no room beside the name', (tester) async {
    final mouse = await mouseAt(tester, belowRow);
    addTearDown(mouse.removePointer);
    final lines = <double, bool>{};
    for (final width in [560.0, 1180.0]) {
      await showRowIn(
        tester,
        _row(RowReports()),
        width: width,
        screenWidth: 1280,
      );
      final resting = _detailOf(tester).top;
      lines[width] = resting < _nameOf(tester).bottom;
      await mouse.moveTo(rowPlace(tester).center);
      await tester.pump();
      expect(_detailOf(tester).top, resting);
      expect(tester.takeException(), isNull);
      await mouse.moveTo(belowRow);
      await tester.pump();
    }
    expect(lines, {560.0: false, 1180.0: true});
  });
}

void _actionTests() {
  testWidgets('the actions of an artist with nothing under the name stand in '
      'the line of the name and of what the page says', (tester) async {
    final mouse = await mouseAt(tester, belowRow);
    addTearDown(mouse.removePointer);
    await showRow(tester, _row(RowReports()));
    await mouse.moveTo(rowPlace(tester).center);
    await tester.pump();
    final middle = _nameOf(tester).center.dy;
    expect(_detailOf(tester).center.dy, closeTo(middle, 1));
    expect(
      tester.getRect(find.text('PLAY NEXT')).center.dy,
      closeTo(middle, 1),
    );
  });
}
