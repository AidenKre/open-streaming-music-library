// What the short sections need of the shared card and the shared track row.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/track_row.dart';

import '../design/print_piece.dart';
import 'card_samples.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

const _longName = 'The Long Way Home Through The Salt Marshes';

Card _card(RowReports reports, {int titleLines = 2}) => Card(
  id: 'c9',
  kind: .album,
  cover: const SizedBox.expand(key: tileCover),
  title: _longName,
  titleLines: titleLines,
  factLines: const ['Ann'],
  actions: [reports.action('Play next'), reports.action('+ Queue')],
  onTap: reports.tap,
);

void _cardTests() {
  testWidgets('a card is a line lower where its title has one line only', (
    tester,
  ) async {
    await showRow(tester, _card(RowReports()), width: 156);
    final withTwo = rowPlace(tester).height;
    await showRow(tester, _card(RowReports(), titleLines: 1), width: 156);
    expect(rowPlace(tester).height, lessThan(withTwo - 10));
  });

  testWidgets('on a small cover the actions stand below each other, each in '
      'its full size and pressed on its own', (tester) async {
    final reports = RowReports();
    await showRow(tester, _card(reports, titleLines: 1), width: 100);
    final mouse = await hoverOver(tester, 'Ann');

    final next = buttonOf(tester, 'Play next');
    final queue = buttonOf(tester, '+ Queue');
    expect(queue.top, greaterThanOrEqualTo(next.bottom));
    expect(queue.center.dx, closeTo(next.center.dx, 1));
    expect(coverPlace(tester).inflate(1).contains(next.topLeft), isTrue);
    expect(coverPlace(tester).inflate(1).contains(queue.bottomRight), isTrue);

    for (final button in [next, queue]) {
      await mouse.moveTo(button.center);
      await tester.pump();
      await mouse.down(button.center);
      await mouse.up();
      await tester.pump();
    }
    expect(reports.all, ['Play next', '+ Queue']);
  });
}

void _trackTests() {
  testWidgets('a compact row with a cover says that it plays where it has no '
      'length', (tester) async {
    TrackRow row({Duration? length}) => TrackRow(
      id: 't7',
      cover: const SizedBox.expand(),
      title: 'Salt Line',
      artist: 'Mira Velde',
      length: length,
      isPlaying: true,
      onTap: (_) {},
    );
    await showRow(tester, row(), screen: .compact);
    expect(
      [for (final line in linesOf(tester, shownRow)) line.text],
      ['Salt Line', 'Mira Velde  ·  Playing'],
    );

    await showRow(
      tester,
      row(length: const Duration(minutes: 3)),
      screen: .compact,
    );
    expect(typedOnRow(tester), isNot(contains('Playing')));
  });
}

void main() {
  _cardTests();
  _trackTests();
}
