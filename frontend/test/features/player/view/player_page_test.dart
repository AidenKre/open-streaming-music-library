import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/page_slim_head_bar.dart';
import 'package:frontend/ui/design/round_button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;
import '../../queue/view/queue_stage.dart' show queueWith, rowOf;
import 'player_page_stage.dart';
import 'player_stage.dart';

/// The page of the player over fakes.
void main() {
  setUpAll(loadAppFonts);

  _commandTests();
  _goToTests();
  _factsTests();
  _slimHeadTests();
  _wheelTests();
}

/// The button called [label], round or not, where a press meets it.
Finder _button(String label) => find
    .byWidgetPredicate(
      (widget) => switch (widget) {
        RoundButton(label: final name) ||
        Button(label: final name) => name == label,
        _ => false,
      },
      description: 'the button $label',
    )
    .hitTestable();

void _commandTests() {
  for (final (window, goTo) in [
    (compactWindow, <String, String>{}),
    (wideWindow, {'Go to album': 'album', 'Go to artist': 'artist'}),
  ]) {
    testWidgets('at ${window.width.round()} px each button sends its own '
        'command once, and none but the first line is on with nothing '
        'playing', (tester) async {
      final stage = PlayerPageStage(tester, playerWith(repeatMode: .all));
      await stage.show(window: window);
      final calls = stage.commands.calls;
      for (final MapEntry(key: label, value: call) in {
        'Shuffle': 'shuffle',
        'Previous track': 'previous',
        'Pause': 'toggle',
        'Next track': 'next',
        'Repeat all': 'repeat',
        ...goTo,
      }.entries) {
        calls.clear();
        await tester.tap(_button(label));
        expect(calls, [call], reason: label);
      }

      calls.clear();
      final more = _button('More actions');
      await tester.tapAt(tester.getCenter(more));
      expect(calls, [
        'more ${tester.getRect(buttonNamed('More actions').first)}',
      ]);

      calls.clear();
      await stage.hand(nothingPlaying());
      for (final label in ['Shuffle', 'Previous track', 'Play', 'Next track']) {
        await tester.tapAt(tester.getCenter(playerButton(label)));
      }
      expect(calls, isEmpty);
      expect(buttonNamed('More actions'), findsNothing);
    });
  }
}

void _goToTests() {
  testWidgets('Go to album and Go to artist are there on a wide page for a '
      'track that has them, and never on a phone', (tester) async {
    for (final (window, album, artist, shown) in [
      (wideWindow, true, true, ['Go to album', 'Go to artist']),
      (wideWindow, false, true, ['Go to artist']),
      (wideWindow, true, false, ['Go to album']),
      (wideWindow, false, false, <String>[]),
      (compactWindow, true, true, <String>[]),
    ]) {
      await PlayerPageStage(
        tester,
        playerWith(canGoToAlbum: album, canGoToArtist: artist),
      ).show(window: window);
      expect(
        [
          for (final label in ['Go to album', 'Go to artist'])
            if (buttonNamed(label).evaluate().isNotEmpty) label,
        ],
        shown,
        reason: '$window $album $artist',
      );
    }
  });
}

/// The source of the track, as it is typed on a wide page.
String _sourceOn(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
    .singleWhere((text) => text.toLowerCase().startsWith('now playing'))
    .toLowerCase();

void _factsTests() {
  testWidgets('a wide page says where the track comes from and in which order, '
      'and only that it plays while that is not known', (tester) async {
    for (final (state, words) in [
      (
        playerWith(shuffleOn: true),
        'now playing  ·  from album: salt and signal, shuffled',
      ),
      (playerWith(), 'now playing  ·  from album: salt and signal, in order'),
      (
        playerWith(source: null, addedByHand: true),
        'now playing  ·  added by you',
      ),
      (playerWith(source: null), 'now playing'),
    ]) {
      await PlayerPageStage(tester, state).show(window: wideWindow);
      expect(_sourceOn(tester), words);
    }
  });

  testWidgets('what is not known of the track leaves no separator and no empty '
      'line', (tester) async {
    for (final (state, words) in [
      (playerWith(artist: null), 'Salt and Signal'),
      (playerWith(album: null), 'Mira Velde'),
      (playerWith(), 'Mira Velde  ·  Salt and Signal'),
    ]) {
      await PlayerPageStage(tester, state, facts: noFacts).show();
      expect(find.text(words).hitTestable(), findsOneWidget);
      expect(find.textContaining('kHz'), findsNothing);
    }
  });
}

Finder _inSlimHead(String text) => find
    .descendant(of: find.byType(PageSlimHeadBar), matching: find.text(text))
    .hitTestable();

void _slimHeadTests() {
  testWidgets('on a phone Close and the button of the menu stay, the track '
      'comes between them once its title has left, and after a skip it is the '
      'new one at the same place', (tester) async {
    final stage = PlayerPageStage(
      tester,
      playerWith(),
      queue: queueWith(added: 0, source: 30),
    );
    await stage.show();
    final close = tester.getRect(_button('Close'));
    final more = tester.getRect(_button('More actions'));

    for (final (offset, isSlim) in [
      (0.0, false),
      (150.0, false),
      (400.0, true),
    ]) {
      await scrollPlayerTo(tester, offset);
      final reason = 'at $offset';
      expect(tester.getRect(_button('Close')), close, reason: reason);
      expect(
        tester.getRect(_button('More actions')).center,
        offsetMoreOrLessEquals(more.center, epsilon: 0.1),
        reason: reason,
      );
      for (final words in ['Night Drive', 'Mira Velde']) {
        expect(
          _inSlimHead(words),
          isSlim ? findsOneWidget : findsNothing,
          reason: '$words $reason',
        );
      }
    }

    final row = tester.getRect(rowOf('Song 5'));
    // Its title takes two lines where that of the track before took one.
    await stage.hand(playerWith(title: longTitle, artist: 'Halcyon Pier'));
    await tester.pump();
    expect(_inSlimHead(longTitle), findsOneWidget);
    expect(_inSlimHead('Halcyon Pier'), findsOneWidget);
    expect(_inSlimHead('Night Drive'), findsNothing);
    expect(tester.getRect(rowOf('Song 5')), row);
  });
}

void _wheelTests() {
  testWidgets('a wheel moves the queue of a wide page only where the pointer '
      'is over it', (tester) async {
    await PlayerPageStage(
      tester,
      playerWith(),
      queue: queueWith(added: 0, source: 30),
    ).show(window: wideWindow);
    final before = tester.getTopLeft(rowOf('Song 1')).dy;
    for (final (at, moved) in [
      (tester.getCenter(find.byType(Cover).first), 0),
      (tester.getCenter(rowOf('Song 2')), 40),
    ]) {
      final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(at);
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 40)));
      await tester.pump();
      expect(tester.getTopLeft(rowOf('Song 1')).dy, before - moved);
    }
    expect(find.byType(PlayerPage), findsOneWidget);
  });
}
