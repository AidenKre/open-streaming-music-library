import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/track_row.dart';

import '../../helpers/app_fonts.dart';
import 'track_row_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _placeTests();
  _playingTests();
  _narrowTests();
}

TrackRow _row({
  String title = 'Salt Line',
  String? detail = '24 MB',
  Duration? length = const Duration(minutes: 3, seconds: 21),
  bool isPlaying = false,
}) => TrackRow(
  id: 'a',
  cover: const SizedBox(),
  title: title,
  artist: 'Mira Velde',
  album: 'Salt and Signal',
  detail: detail,
  length: length,
  factsBeside: true,
  isPlaying: isPlaying,
  tickBox: .empty,
  onTap: (_) {},
);

const _names = 'Mira Velde  ·  Salt and Signal';
const _facts = '24 MB  ·  3:21';

void _placeTests() => group('a row with its facts beside it', () {
  for (final screen in RowScreen.values) {
    testWidgets('has the artist and the album under the title and the facts at '
        'the right end, on ${screen.name}', (tester) async {
      await showRow(tester, _row(), screen: screen);
      final title = placeOf(tester, 'Salt Line');
      final names = placeOf(tester, _names);
      final facts = placeOf(tester, _facts);
      expect(names.left, moreOrLessEquals(title.left, epsilon: 0.1));
      expect(names.top, greaterThan(title.bottom - 4));
      expect(facts.right, greaterThan(screen.left + screen.width - 20));

      await showRow(tester, _row(detail: null), screen: screen);
      expect(
        placeOf(tester, '3:21').right,
        moreOrLessEquals(facts.right, epsilon: 0.1),
      );
      await showRow(tester, _row(detail: null, length: null), screen: screen);
      expect(find.textContaining('null'), findsNothing);
    });
  }
});

void _playingTests() => group('while the track plays, a row', () {
  for (final screen in RowScreen.values) {
    testWidgets('keeps its length, where another says that it plays, on '
        '${screen.name}', (tester) async {
      await showRow(tester, _row(isPlaying: true), screen: screen);
      expect(find.text(_facts), findsOneWidget);
      expect(find.textContaining('Playing'), findsNothing);
      expect(find.text(_names), findsOneWidget);
    });
  }
});

void _narrowTests() => group('in little room', () {
  testWidgets('a long title gives way to the facts', (tester) async {
    await showRow(
      tester,
      _row(title: 'A title that is much too long for the line of a phone'),
      screen: .compact,
      width: 320,
    );
    expect(tester.takeException(), isNull);
    expect(placeOf(tester, _facts).right, lessThanOrEqualTo(320));
  });
});
