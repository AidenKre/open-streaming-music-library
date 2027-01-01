import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/printed_line.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'now_playing_stage.dart';
import 'player_stage.dart';

/// What the section of Home shows of the track that plays, and what a press on
/// each part does.
void main() {
  setUpAll(loadAppFonts);

  _pressTests();
  _goToTests();
  _sourceTests();
  _nextTests();
  _captionTests();
  _progressTests();
  _nothingPlayingTests();
}

/// The buttons, from the top and from the left.
List<String> _buttons(WidgetTester tester) => [
  for (final button in tester.widgetList<Button>(find.byType(Button)))
    button.label,
];

List<String> _texts(WidgetTester tester) => [
  for (final line in nowPlayingLines(tester)) line.text,
];

PrintedLine _line(WidgetTester tester) =>
    tester.widget<PrintedLine>(find.byType(PrintedLine));

void _pressTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width.round()} px a tap anywhere on the section and '
        'one on Open player each open the player once, and one on the first '
        'button only plays or pauses', (tester) async {
      for (final (playing, label) in [(true, 'Pause'), (false, 'Play')]) {
        final commands = await showNowPlaying(
          tester,
          playerWith(playing: playing),
          size: size,
        );

        final openers = {
          'the cover': tester.getCenter(find.byType(Cover)),
          'the title': tester.getCenter(find.byType(Display)),
          'the source': placeOfLine(
            tester,
            'From album: Salt and Signal  ·  in order',
          ).center,
          'the progress': tester.getCenter(find.byType(PrintedLine)),
          'the free room at the right':
              tester.getTopRight(nowPlaying) + const Offset(-4, 8),
          'Open player': tester.getCenter(buttonNamed('Open player')),
        };
        for (final MapEntry(key: part, value: at) in openers.entries) {
          commands.calls.clear();
          await tester.tapAt(at);
          await tester.pump();
          expect(commands.calls, ['now playing'], reason: part);
        }

        commands.calls.clear();
        await tester.tap(buttonNamed(label));
        await tester.pump();
        expect(commands.calls, ['toggle']);
      }
    });
  }
}

void _goToTests() {
  testWidgets('only a wide window has Go to album and Go to artist, each only '
      'where the library knows the one of the track', (tester) async {
    const always = ['Pause', 'Open player'];
    for (final (size, canGoToAlbum, canGoToArtist, goTo) in [
      (desktopWindow, true, true, ['Go to album', 'Go to artist']),
      (desktopWindow, true, false, ['Go to album']),
      (desktopWindow, false, true, ['Go to artist']),
      (desktopWindow, false, false, <String>[]),
      (phoneWindow, true, true, <String>[]),
      (const Size(999, 800), true, true, <String>[]),
    ]) {
      final commands = await showNowPlaying(
        tester,
        playerWith(canGoToAlbum: canGoToAlbum, canGoToArtist: canGoToArtist),
        size: size,
      );
      expect(_buttons(tester), [...always, ...goTo], reason: '$size');

      for (final label in goTo) {
        await tester.tap(buttonNamed(label));
        await tester.pump();
      }
      expect(commands.calls, [
        if (goTo.contains('Go to album')) 'album',
        if (goTo.contains('Go to artist')) 'artist',
      ]);
    }
  });
}

void _sourceTests() {
  const artist = ArtistOrigin(ArtistUI(id: 7, name: 'Oda Brink'));
  testWidgets('it says which album or artist the music comes from, or that it '
      'is the library, and in which order', (tester) async {
    for (final size in [phoneWindow, desktopWindow]) {
      for (final (source, shuffleOn, line) in [
        (sampleSource, true, 'From album: Salt and Signal  ·  shuffled'),
        (sampleSource, false, 'From album: Salt and Signal  ·  in order'),
        (artist, false, 'From artist: Oda Brink  ·  in order'),
        (const LibraryOrigin(), true, 'From your library  ·  shuffled'),
      ]) {
        await showNowPlaying(
          tester,
          playerWith(source: source, shuffleOn: shuffleOn),
          size: size,
        );
        final shown = _texts(tester).where((text) => text.startsWith('From'));
        expect(shown, [line], reason: '$size');
      }
    }
  });

  testWidgets('for a track that the user added it says so, and names no source '
      'and no order', (tester) async {
    for (final size in [phoneWindow, desktopWindow]) {
      final added = playerWith(source: null, addedByHand: true);
      await showNowPlaying(tester, added, size: size);
      expect(_texts(tester), contains('Added by you'));
      expect(_texts(tester).where((text) => text.contains('From')), isEmpty);
    }
  });

  testWidgets('while it is not known where the music comes from the line is '
      'left out, and nothing moves when it comes', (tester) async {
    for (final size in [phoneWindow, desktopWindow]) {
      await showNowPlaying(tester, playerWith(), size: size);
      final known = tester.getRect(buttonNamed('Pause'));

      await showNowPlaying(tester, playerWith(source: null), size: size);
      expect(_texts(tester).where((text) => text.contains('From')), isEmpty);
      expect(tester.getRect(buttonNamed('Pause')), known, reason: '$size');
    }
  });
}

void _nextTests() {
  testWidgets('a wide window names the next track with its artist if that is '
      'known, and has no line without a next one', (tester) async {
    Rect? goToAlbum;
    for (final (next, lines) in [
      (sampleNext, ['Next: Glass Harbour  ·  Halcyon Pier']),
      ((title: 'Two Lamps', artist: null), ['Next: Two Lamps']),
      (null, <String>[]),
    ]) {
      await showNowPlaying(tester, playerWith(next: next), size: desktopWindow);
      expect(_texts(tester).where((text) => text.startsWith('Next')), lines);

      final button = tester.getRect(buttonNamed('Go to album'));
      expect(button, goToAlbum ??= button, reason: 'it stays, with $next');
    }

    await showNowPlaying(tester, playerWith(), size: phoneWindow);
    expect(_texts(tester).where((text) => text.startsWith('Next')), isEmpty);
  });
}

void _captionTests() {
  testWidgets('the caption has the position, and the length only where it is '
      'known', (tester) async {
    for (final size in [phoneWindow, desktopWindow]) {
      for (final (length, position, caption) in [
        (sampleLength, samplePosition, 'NOW PLAYING  ·  1:48 OF 4:12'),
        (null, samplePosition, 'NOW PLAYING  ·  1:48'),
        (Duration.zero, samplePosition, 'NOW PLAYING  ·  1:48'),
        (
          const Duration(minutes: 90),
          const Duration(hours: 1, minutes: 1, seconds: 5),
          'NOW PLAYING  ·  1:01:05 OF 1:30:00',
        ),
      ]) {
        await showNowPlaying(
          tester,
          playerWith(length: length),
          size: size,
          position: position,
        );
        expect(_texts(tester).where((text) => text.startsWith('NOW')), [
          caption,
        ], reason: '$size');
      }
    }
  });
}

void _progressTests() {
  testWidgets('the progress looks unknown while the track loads and without a '
      'length, and nothing else changes while it loads', (tester) async {
    for (final size in [phoneWindow, desktopWindow]) {
      await showNowPlaying(tester, playerWith(), size: size);
      expect(_line(tester).value, closeTo(108 / 252, 1e-9));
      expect(_line(tester).handleInk, isNotNull);
      expect(spokenNode('Position').getSemanticsData().value, '1:48 of 4:12');
      final lines = nowPlayingLines(tester);
      final buttons = _buttons(tester);

      await showNowPlaying(tester, playerWith(loading: true), size: size);
      expect(_line(tester).value, isNull, reason: '$size, loading');
      expect(spokenNode('Position').getSemanticsData().value, isEmpty);
      expect(nowPlayingLines(tester), lines, reason: '$size');
      expect(_buttons(tester), buttons, reason: '$size');

      await showNowPlaying(tester, playerWith(length: null), size: size);
      expect(_line(tester).value, isNull, reason: '$size, without a length');
    }
  });
}

void _nothingPlayingTests() {
  testWidgets('nothing playing has an empty cover, the sentence of the hint if '
      'there is one, and nothing to press', (tester) async {
    for (final size in [phoneWindow, desktopWindow]) {
      for (final (hint, sentences) in [
        (null, <String>[]),
        (
          NothingPlayingHint.libraryEmpty,
          ['The library is empty: upload music first'],
        ),
      ]) {
        final commands = await showNowPlaying(
          tester,
          nothingPlaying(hint),
          size: size,
          position: Duration.zero,
        );
        expect(
          _texts(tester).join(' '),
          ['NOTHING PLAYING', ...sentences].join(' '),
          reason: '$size',
        );
        expect(find.byType(CoverPlaceholder), findsOneWidget);
        expect(find.byType(Button), findsNothing);
        expect(find.byType(PrintedLine), findsNothing);

        await tester.tapAt(tester.getCenter(find.byType(Display)));
        await tester.pump();
        expect(commands.calls, isEmpty);
      }
    }
  });
}
