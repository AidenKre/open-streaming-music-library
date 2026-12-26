import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/slider.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/print_piece.dart' show linesOf;
import 'player_stage.dart';

/// Who gets the room of the bar of a wide window where there is little.
void main() {
  setUpAll(loadAppFonts);
  _largeTextTests();
  _longQueueTests();
  _plainTextTests();
}

/// How many letters of the title and of the artist are shown, without the '…'.
({int title, int artist}) _shownLetters(WidgetTester tester) {
  int lettersOf(String whole) => linesOf(tester, playerSection)
      .map((line) => line.text.replaceAll('…', ''))
      .firstWhere((text) => text.isNotEmpty && whole.startsWith(text))
      .length;
  return (title: lettersOf(longTitle), artist: lettersOf(longArtist));
}

void _largeTextTests() {
  for (final length in const [
    Duration(minutes: 4, seconds: 12),
    Duration(minutes: 12, seconds: 34),
    Duration(hours: 1, minutes: 2, seconds: 3),
  ]) {
    testWidgets('with text at 130% the bar shows twelve letters of the title '
        'and the artist and a slider that can be used, for $length', (
      tester,
    ) async {
      setTextScale(tester, 1.3);
      for (final width in [1000.0, 1024.0, 1240.0]) {
        for (final waiting in [7, 1234, 48000]) {
          await showPlayer(
            tester,
            playerWith(title: longTitle, artist: longArtist, length: length),
            width: width,
            queueCount: waiting,
          );
          final reason = '$width wide, $waiting waiting';
          expect(tester.takeException(), isNull, reason: reason);
          final shown = _shownLetters(tester);
          expect(shown.title, greaterThanOrEqualTo(12), reason: reason);
          expect(shown.artist, greaterThanOrEqualTo(12), reason: reason);
          expect(
            tester.getSize(find.byType(Slider)).width,
            greaterThan(40),
            reason: reason,
          );
          expect(find.text('QUEUE $waiting'), findsOneWidget, reason: reason);
          final nowPlaying = buttonNamed('Now playing').hitTestable();
          expect(nowPlaying, findsOneWidget, reason: reason);
        }
      }
    });
  }
  testWidgets("with text at 130% a window that has room for the words of 'Now "
      "playing' with plain text has its sign alone", (tester) async {
    for (final (scale, words) in [(1.0, findsOneWidget), (1.3, findsNothing)]) {
      setTextScale(tester, scale);
      await showPlayer(
        tester,
        playerWith(title: longTitle, artist: longArtist),
        width: 1100,
      );
      expect(find.text('NOW PLAYING'), words, reason: '$scale');
      expect(buttonNamed('Now playing').hitTestable(), findsOneWidget);
    }
  });
}

void _longQueueTests() {
  testWidgets('with a long queue and a track of over an hour the narrowest bar '
      'shows twelve letters of the title, also with nearly plain text', (
    tester,
  ) async {
    for (final scale in [1.0, 1.05]) {
      setTextScale(tester, scale);
      await showPlayer(
        tester,
        playerWith(
          title: longTitle,
          artist: longArtist,
          length: const Duration(hours: 1, minutes: 2, seconds: 3),
        ),
        width: 1000,
        queueCount: 48000,
      );
      expect(
        _shownLetters(tester).title,
        greaterThanOrEqualTo(12),
        reason: '$scale',
      );
    }
  });
}

void _plainTextTests() {
  testWidgets('with plain text the bar has the words of its buttons at every '
      'width, and ten letters of the title at the least one', (tester) async {
    for (final width in [1000.0, 1280.0]) {
      await showPlayer(
        tester,
        playerWith(title: longTitle, artist: longArtist),
        width: width,
      );
      expect(find.text('NOW PLAYING'), findsOneWidget, reason: '$width');
      expect(_shownLetters(tester).title, greaterThanOrEqualTo(10));
    }
  });
}
