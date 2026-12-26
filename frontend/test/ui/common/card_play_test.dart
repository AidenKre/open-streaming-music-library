import 'dart:ui' show Tristate;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tick_box.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart' show pressKey;
import '../../helpers/typed_parts.dart';
import 'card_samples.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

const _playAlbum = 'Play White Room';
const _pauseAlbum = 'Pause White Room';
const _playArtist = 'Play Mira Velde';
const _shuffleArtist = 'Shuffle Mira Velde';

void main() {
  setUpAll(loadAppFonts);

  _albumReportTests();
  _pauseTests();
  _artistReportTests();
  _givenTests();
  _offTests();
}

/// Presses the button called [label] in its middle, near a corner and with a
/// screen reader.
Future<void> _pressInEveryWay(WidgetTester tester, String label) async {
  final button = buttonOf(tester, label);
  for (final place in [
    button.center,
    button.topLeft + const Offset(3, 3),
    button.bottomRight - const Offset(3, 3),
  ]) {
    await tester.tapAt(place);
    await tester.pump();
  }
  tester.semantics.tap(find.semantics.byLabel(label));
  await tester.pump();
}

void _albumReportTests() {
  for (final screen in RowScreen.values) {
    testWidgets('Play of an album is a square of 44 pixels in the lower right '
        'corner of the cover, and each press on it is reported once and does '
        'not open the album, ${screen.name}', (tester) async {
      final reports = RowReports();
      await showTile(
        tester,
        .album,
        sampleTile(.album, reports, hasPlay: true),
        screen: screen,
      );

      final button = buttonOf(tester, _playAlbum);
      expect(button.size, const Size.square(44));
      expect(
        button.bottomRight,
        offsetMoreOrLessEquals(coverPlace(tester).bottomRight, epsilon: 3),
      );

      await _pressInEveryWay(tester, _playAlbum);
      expect(reports.all, List.filled(4, 'play c9'));
    });
  }
}

void _pauseTests() {
  for (final canPlay in [true, false]) {
    testWidgets('Pause stands in the place of Play on the cover of an album, '
        'is spoken with its name, and each press on it is reported once and '
        'does not open the album, '
        '${canPlay ? 'which can play' : 'of which nothing can be started'}', (
      tester,
    ) async {
      final reports = RowReports();
      Widget tile({required bool hasPause}) => sampleTile(
        .album,
        reports,
        isPlaying: true,
        canPlay: canPlay,
        hasPlay: true,
        hasPause: hasPause,
      );
      await showTile(tester, .album, tile(hasPause: false));
      final play = buttonOf(tester, _playAlbum);

      await showTile(tester, .album, tile(hasPause: true));
      expect(spokenLabels(tester).skip(1), [_pauseAlbum]);
      expect(buttonOf(tester, _pauseAlbum), play);

      await _pressInEveryWay(tester, _pauseAlbum);
      expect(reports.all, List.filled(4, 'pause c9'));
    });
  }

  testWidgets('an album that is heard has no Pause while it can be picked', (
    tester,
  ) async {
    for (final look in [null, ...TickBoxLook.values]) {
      await showTile(
        tester,
        .album,
        sampleTile(
          .album,
          RowReports(),
          isPlaying: true,
          tickBox: look,
          hasPlay: true,
          hasPause: true,
        ),
      );
      expect(
        spokenLabels(tester).skip(1),
        look == null ? [_pauseAlbum] : isEmpty,
        reason: '$look',
      );
      expect(buttonPlaces(tester), hasLength(look == null ? 1 : 0));
    }
  });
}

void _artistReportTests() {
  testWidgets('Play and Shuffle of a framed artist have their words, and each '
      'press on one is reported once and does not open the artist', (
    tester,
  ) async {
    final reports = RowReports();
    await showTile(
      tester,
      .framedArtist,
      sampleTile(.framedArtist, reports, hasPlay: true, hasShuffle: true),
    );
    expect(
      placeOf(tester, 'PLAY').right,
      lessThan(placeOf(tester, 'SHUFFLE').left),
    );

    for (final label in [_playArtist, _shuffleArtist]) {
      expect(buttonOf(tester, label).height, greaterThanOrEqualTo(44));
      await _pressInEveryWay(tester, label);
    }
    expect(reports.all, [
      ...List.filled(4, 'play c9'),
      ...List.filled(4, 'shuffle c9'),
    ]);
  });
}

void _givenTests() {
  for (final (kind, :hasPlay, :hasShuffle, :spoken) in [
    (TileKind.album, hasPlay: true, hasShuffle: false, spoken: [_playAlbum]),
    (TileKind.album, hasPlay: false, hasShuffle: false, spoken: <String>[]),
    (
      TileKind.framedArtist,
      hasPlay: true,
      hasShuffle: true,
      spoken: [_playArtist, _shuffleArtist],
    ),
    (
      TileKind.framedArtist,
      hasPlay: true,
      hasShuffle: false,
      spoken: [_playArtist],
    ),
    (
      TileKind.framedArtist,
      hasPlay: false,
      hasShuffle: true,
      spoken: [_shuffleArtist],
    ),
    (
      TileKind.framedArtist,
      hasPlay: false,
      hasShuffle: false,
      spoken: <String>[],
    ),
  ]) {
    testWidgets('a card at rest has only the play buttons the page gives, '
        '${kind.name}: $spoken', (tester) async {
      await showTile(
        tester,
        kind,
        sampleTile(
          kind,
          RowReports(),
          hasPlay: hasPlay,
          hasShuffle: hasShuffle,
        ),
      );

      expect(spokenLabels(tester).skip(1), spoken);
      expect(buttonPlaces(tester), hasLength(spoken.length));
    });
  }
}

void _offTests() {
  for (final (kind, labels) in [
    (TileKind.album, [_playAlbum]),
    (TileKind.framedArtist, [_playArtist, _shuffleArtist]),
  ]) {
    testWidgets('$labels of a card in which nothing can play are spoken as '
        'off, take no focus, and a press on them reports nothing, not even a '
        'tap on the card', (tester) async {
      final reports = RowReports();
      await showTile(
        tester,
        kind,
        sampleTile(
          kind,
          reports,
          canPlay: false,
          hasActions: false,
          hasMore: false,
          hasPlay: true,
          hasShuffle: true,
        ),
      );

      for (final label in labels) {
        expect(
          spokenNode(label).getSemanticsData().flagsCollection.isEnabled,
          Tristate.isFalse,
          reason: label,
        );
        await tester.tapAt(buttonOf(tester, label).center);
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
}
