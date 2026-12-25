import 'dart:ui' show Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/rule.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart' show pressKey;
import '../../helpers/typed_parts.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

const _play = 'Play Mira Velde';
const _shuffle = 'Shuffle Mira Velde';

/// What a screen reader finds on the row after the row itself.
List<String> _spokenButtons(WidgetTester tester) =>
    spokenLabels(tester).skip(1).toList();

void main() {
  setUpAll(loadAppFonts);

  _reportTests();
  _ruledTests();
  _givenTests();
  _offTests();
}

void _reportTests() {
  for (final screen in RowScreen.values) {
    testWidgets('Play and Shuffle of an artist are 48 pixels large, and each '
        'press on one is reported once and does not open the artist, '
        '${screen.name}', (tester) async {
      final reports = RowReports();
      await showRow(tester, sampleRow(.artist, reports), screen: screen);

      for (final label in [_play, _shuffle]) {
        final button = roundButton(label);
        expect(tester.getSize(button), const Size.square(48), reason: label);
        await tester.tapAt(tester.getCenter(button));
        await tester.pump();
        // Right at the edge, where the ring does not reach.
        await tester.tapAt(tester.getRect(button).centerLeft.translate(1, 0));
        await tester.pump();
        tester.semantics.tap(find.semantics.byLabel(label));
      }

      expect(reports.all, [
        ...List.filled(3, 'play c9'),
        ...List.filled(3, 'shuffle c9'),
      ]);
      expect(
        tester.getRect(roundButton(_play)).right,
        lessThanOrEqualTo(tester.getRect(roundButton(_shuffle)).left),
      );
    });
  }
}

void _ruledTests() {
  for (final screen in RowScreen.values) {
    testWidgets(
      'a press on the lowest pixels of Play and Shuffle, where the '
      'rule of the row lies over them, is one on the button, ${screen.name}',
      (tester) async {
        final reports = RowReports();
        await showRow(
          tester,
          sampleRow(.artist, reports, ruled: true),
          screen: screen,
        );

        for (final label in [_play, _shuffle]) {
          final button = tester.getRect(roundButton(label));
          final rule = tester.getRect(find.byType(Rule));
          for (final fromBottom in [1.0, 5.9]) {
            final place = button.bottomCenter.translate(0, -fromBottom);
            expect(rule.contains(place), isTrue);
            await tester.tapAt(place);
            await tester.pump();
          }
        }

        expect(reports.all, ['play c9', 'play c9', 'shuffle c9', 'shuffle c9']);
      },
    );
  }
}

void _givenTests() {
  for (final (:hasPlay, :hasShuffle) in [
    (hasPlay: true, hasShuffle: true),
    (hasPlay: true, hasShuffle: false),
    (hasPlay: false, hasShuffle: true),
    (hasPlay: false, hasShuffle: false),
  ]) {
    testWidgets('an artist has only the play buttons the page gives, also at '
        'rest, Play: $hasPlay, Shuffle: $hasShuffle', (tester) async {
      for (final screen in RowScreen.values) {
        await showRow(
          tester,
          sampleRow(
            .artist,
            RowReports(),
            hasPlay: hasPlay,
            hasShuffle: hasShuffle,
            hasMore: false,
          ),
          screen: screen,
        );
        final given = [if (hasPlay) _play, if (hasShuffle) _shuffle];
        expect(_spokenButtons(tester), given, reason: screen.name);
        expect(buttonPlaces(tester), hasLength(given.length));
      }
    });
  }
}

void _offTests() {
  testWidgets('Play and Shuffle of an artist of whom nothing can play are '
      'spoken as off, take no focus, and a press on them reports nothing, not '
      'even a tap on the row', (tester) async {
    final reports = RowReports();
    await showRow(
      tester,
      sampleRow(.artist, reports, canPlay: false, hasMore: false),
      screen: .compact,
    );

    for (final label in [_play, _shuffle]) {
      expect(
        spokenNode(label).getSemanticsData().flagsCollection.isEnabled,
        Tristate.isFalse,
        reason: label,
      );
      await tester.tapAt(tester.getCenter(roundButton(label)));
      await tester.pump();
    }
    expect(reports.all, isEmpty);

    for (var stop = 0; stop < 3; stop++) {
      await pressKey(tester, LogicalKeyboardKey.tab);
      await pressKey(tester, LogicalKeyboardKey.enter);
    }
    expect(reports.all, everyElement('tap c9'));
    expect(reports.all, isNotEmpty);
  });
}
