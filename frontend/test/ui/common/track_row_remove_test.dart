import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/track_row.dart';

import 'track_row_stage.dart';

void main() {
  _pressTests();
  _drawingTests();
}

TrackRow _row(
  RowReports reports, {
  int? number = 1,
  bool isNext = false,
  bool canPlay = true,
}) => TrackRow(
  id: 't7',
  number: number,
  cover: const SizedBox.expand(key: ValueKey('cover')),
  title: 'Salt Line',
  artist: 'Mira Velde',
  length: const Duration(minutes: 3, seconds: 21),
  isNext: isNext,
  canPlay: canPlay,
  onTap: reports.tap,
  onLongPress: reports.longPress,
  onRemove: (id) => reports.all.add('remove $id'),
);

final _remove = find.bySemanticsLabel('Remove Salt Line');

void _pressTests() {
  for (final screen in RowScreen.values) {
    testWidgets('on a ${screen.name} screen the x is always there in a target '
        'of 44 pixels, and is no tap on the row', (tester) async {
      final reports = RowReports();
      await showRow(tester, _row(reports), screen: screen);
      expect(_remove.hitTestable(), findsOneWidget);
      expect(tester.getSize(_remove), const Size(44, 44));

      await tester.tap(_remove);
      expect(reports.all, ['remove t7']);
    });
  }

  testWidgets('a row with an x takes a tap also while its track cannot play', (
    tester,
  ) async {
    final reports = RowReports();
    await showRow(tester, _row(reports, canPlay: false));
    await tester.tap(find.text('Salt Line', findRichText: true));
    expect(reports.all, ['tap t7']);
  });
}

void _drawingTests() {
  testWidgets('a row with an x keeps the room of a number that it does not '
      'have, so that the covers stand under each other', (tester) async {
    Future<Rect> coverWith({required int? number}) async {
      await showRow(tester, _row(RowReports(), number: number));
      return tester.getRect(find.byKey(const ValueKey('cover')));
    }

    final cover = await coverWith(number: 12);
    expect(cover.size, const Size(36, 36));
    expect(await coverWith(number: null), cover);
  });

  testWidgets('in a queue the next track is spoken as such and not marked with '
      'a word', (tester) async {
    await showRow(tester, _row(RowReports(), isNext: true));
    expect(typedOnRow(tester).toUpperCase(), isNot(contains('NEXT')));
    expect(spokenRow(tester, 'Salt Line').label, contains('Next'));
  });
}
