import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/playing_bars.dart';
import 'package:frontend/ui/design/printed_line.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slider.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show linesOf;
import 'player_stage.dart';

/// What the sections of the player show, and what a press on each part does.
void main() {
  setUpAll(loadAppFonts);

  _commandTests();
  _openTests();
  _buttonStateTests();
  _buttonSizeTests();
  _barsTests();
  _lineTests();
  _spokenPositionTests();
  _timeTests();
  _sliderPlaceTests();
  _nothingPlayingTests();
}

const _three = {
  'Previous track': 'previous',
  'Pause': 'toggle',
  'Next track': 'next',
};
const _five = {'Shuffle': 'shuffle', ..._three, 'Repeat': 'repeat'};

void _commandTests() {
  for (final (width, controls) in [
    (390.0, _three),
    (479.0, _three),
    (480.0, _five),
    (1000.0, _five),
    (1280.0, _five),
  ]) {
    testWidgets('at ${width.round()} px a press on each of '
        '${controls.keys.join(', ')}, from the left, sends its command once', (
      tester,
    ) async {
      var opened = 0;
      final commands = await showPlayer(
        tester,
        playerWith(),
        width: width,
        onOpenPlayer: () => opened++,
      );

      final buttons = playerButtons(tester);
      expect([for (final button in buttons) button.label], controls.keys);
      for (final button in buttons) {
        await tester.tap(playerButton(button.label));
        await tester.pump();
      }
      expect(commands.calls, controls.values);
      expect(opened, 0);
    });
  }
}

void _openTests() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('at ${width.round()} px a tap on the cover, the title or the '
        'artist opens the player once and sends nothing', (tester) async {
      var opened = 0;
      final commands = await showPlayer(
        tester,
        playerWith(),
        width: width,
        onOpenPlayer: () => opened++,
      );

      final track = [
        find.byType(CoverPlaceholder),
        find.text('Night Drive'),
        find.text('Mira Velde'),
      ];
      for (final (index, part) in track.indexed) {
        await tester.tapAt(tester.getCenter(part));
        expect(opened, index + 1, reason: '$part');
      }
      expect(commands.calls, isEmpty);
    });
  }
}

void _buttonStateTests() {
  testWidgets('the play button shows what the listener wants, also while the '
      'track loads', (tester) async {
    for (final width in [390.0, 1280.0]) {
      for (final (state, label, sign) in [
        (playerWith(), 'Pause', OsmlSign.pause),
        (playerWith(playing: false), 'Play', OsmlSign.play),
        (playerWith(loading: true), 'Pause', OsmlSign.pause),
        (playerWith(playing: false, loading: true), 'Play', OsmlSign.play),
      ]) {
        await showPlayer(tester, state, width: width);
        final buttons = playerButtons(tester);
        final play = buttons[buttons.length ~/ 2];
        expect(play.label, label, reason: '$width');
        expect(play.sign, sign, reason: '$width');
        expect(play.isBusy, isFalse, reason: '$width');
      }
    }
  });

  testWidgets('Shuffle and Repeat are each marked by their own state, and a '
      'screen reader hears what is repeated', (tester) async {
    for (final width in [480.0, 1280.0]) {
      for (final (state, shuffleOn, repeat, repeatOn) in [
        (playerWith(), false, 'Repeat', false),
        (playerWith(shuffleOn: true), true, 'Repeat', false),
        (playerWith(repeatMode: .all), false, 'Repeat all', true),
        (playerWith(repeatMode: .one), false, 'Repeat one', true),
      ]) {
        await showPlayer(tester, state, width: width);
        final buttons = playerButtons(tester);
        expect(buttons.first.isOn, shuffleOn, reason: '$width $repeat');
        expect(buttons.last.label, repeat, reason: '$width');
        expect(buttons.last.isOn, repeatOn, reason: '$width $repeat');
      }
    }
  });
}

void _buttonSizeTests() {
  testWidgets('the mini player has smaller buttons than the wide bar', (
    tester,
  ) async {
    for (final (width, size) in [
      (390.0, RoundButtonSize.miniPlayer),
      (480.0, RoundButtonSize.miniPlayer),
      (1000.0, RoundButtonSize.small),
    ]) {
      await showPlayer(tester, playerWith(), width: width);
      expect(
        {for (final button in playerButtons(tester)) button.size},
        {size},
        reason: '$width',
      );
    }
  });
}

void _barsTests() {
  testWidgets('the moving bars stand in the wide bar only while it plays', (
    tester,
  ) async {
    for (final (width, state, count) in [
      (1280.0, playerWith(), 1),
      (1280.0, playerWith(playing: false), 0),
      (390.0, playerWith(), 0),
    ]) {
      await showPlayer(tester, state, width: width);
      expect(
        find.byType(PlayingBars),
        findsNWidgets(count),
        reason: '$width, playing ${state.playing}',
      );
    }
  });
}

SemanticsData _spokenPosition() => spokenNode('Position').getSemanticsData();

void _lineTests() {
  testWidgets('the line shows how far the track is, and looks unknown without '
      'a length to measure it by', (tester) async {
    for (final width in [390.0, 1280.0]) {
      await showPlayer(tester, playerWith(), width: width);
      expect(_spokenPosition().value, '1:48 of 4:12');

      for (final length in [null, Duration.zero]) {
        await showPlayer(tester, playerWith(length: length), width: width);
        expect(_spokenPosition().value, isEmpty, reason: '$width, $length');
        final line = tester.widget<PrintedLine>(find.byType(PrintedLine));
        expect(line.value, isNull, reason: '$width, $length');
      }
    }
  });
}

void _spokenPositionTests() {
  testWidgets('a screen reader hears the position as a time in the mini player '
      'as in the wide bar, in whole seconds, with hours from one hour on, and '
      'never past the length', (tester) async {
    for (final width in [390.0, 1280.0]) {
      for (final (length, position, spoken) in [
        (sampleLength, const Duration(milliseconds: 108900), '1:48 of 4:12'),
        (sampleLength, const Duration(minutes: 5), '4:12 of 4:12'),
        (
          const Duration(minutes: 90),
          const Duration(hours: 1, minutes: 1, seconds: 5),
          '1:01:05 of 1:30:00',
        ),
      ]) {
        await showPlayer(
          tester,
          playerWith(length: length),
          width: width,
          position: position,
        );
        expect(_spokenPosition().value, spoken, reason: '$width, $position');
      }
    }
  });
}

/// The texts of the section but for the signs of its buttons, from the left
/// and from the top.
List<String> _textsOf(WidgetTester tester) {
  final corner = tester.getTopLeft(playerSection);
  final buttons = [
    for (final button in find.byType(RoundButton).evaluate())
      tester.getRect(find.byWidget(button.widget)).shift(-corner),
  ];
  final lines = [
    for (final line in linesOf(tester, playerSection))
      if (!buttons.any((button) => button.contains(line.rect.center))) line,
  ];
  lines.sort((a, b) {
    final isUnder = (a.rect.left - b.rect.left).abs() < 4;
    return isUnder
        ? a.rect.top.compareTo(b.rect.top)
        : a.rect.left.compareTo(b.rect.left);
  });
  return [for (final line in lines) line.text];
}

void _timeTests() {
  testWidgets('the wide bar has the position and the length with hours only '
      'from one hour on, and leaves out what is not known', (tester) async {
    for (final (state, position, texts) in [
      (playerWith(), samplePosition, ['1:48', '4:12']),
      (
        playerWith(length: const Duration(minutes: 90)),
        const Duration(hours: 1, minutes: 1, seconds: 5),
        ['1:01:05', '1:30:00'],
      ),
      (playerWith(length: null), samplePosition, ['1:48']),
    ]) {
      await showPlayer(tester, state, width: 1280, position: position);
      expect(_textsOf(tester), ['Night Drive', 'Mira Velde', ...texts]);
    }

    await showPlayer(tester, playerWith(artist: null), width: 1280);
    expect(_textsOf(tester), ['Night Drive', '1:48', '4:12']);
  });

  testWidgets('the mini player has the title over the artist, no times, and no '
      'line for an artist that is not known', (tester) async {
    await showPlayer(tester, playerWith(), width: 390);
    expect(_textsOf(tester), ['Night Drive', 'Mira Velde']);

    await showPlayer(tester, playerWith(artist: null), width: 390);
    expect(_textsOf(tester), ['Night Drive']);
  });
}

void _sliderPlaceTests() {
  testWidgets('the slider stays where it is when the position gets another '
      'digit', (tester) async {
    Future<Rect> sliderAt(Duration position) async {
      await showPlayer(
        tester,
        playerWith(length: const Duration(minutes: 12)),
        width: 1280,
        position: position,
      );
      return tester.getRect(find.byType(Slider));
    }

    expect(
      await sliderAt(const Duration(minutes: 10)),
      await sliderAt(const Duration(minutes: 9, seconds: 59)),
    );
  });
}

void _nothingPlayingTests() {
  const hint = NothingPlayingHint.downloadsPlayOffline;
  for (final (width, sentence) in [
    (390.0, 'Downloaded music plays offline'),
    (480.0, 'Downloaded music plays offline'),
    (1280.0, 'Offline: your downloaded music still plays'),
  ]) {
    testWidgets('at ${width.round()} px nothing playing has an empty cover and '
        'an empty line, the words of the hint if there is one, and nothing to '
        'press', (tester) async {
      for (final (state, texts) in [
        (nothingPlaying(), ['Nothing playing']),
        (nothingPlaying(hint), ['Nothing playing', sentence]),
      ]) {
        var opened = 0;
        final commands = await showPlayer(
          tester,
          state,
          width: width,
          position: Duration.zero,
          onOpenPlayer: () => opened++,
        );
        expect(_textsOf(tester), texts);
        expect(find.byType(CoverPlaceholder), findsOneWidget);
        expect(find.byType(RoundButton), findsNothing);
        expect(find.byType(Slider), findsNothing);
        final line = tester.widget<PrintedLine>(find.byType(PrintedLine));
        expect((line.value, line.handleInk), (0, null));
        expect(find.semantics.byLabel('Position'), findsNothing);

        await tester.tapAt(tester.getCenter(find.text('Nothing playing')));
        expect(opened, 0);
        expect(commands.calls, isEmpty);
      }
    });
  }
}
