import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/seekable_length.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/ui/design/printed_line.dart';
import 'package:frontend/ui/design/slider.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/pump_app.dart';
import '../../../ui/design/slider_rig.dart' show isSliderFocused;
import '../player_harness.dart';
import 'player_stage.dart';

/// The slider of the wide bar over the real view models.
void main() {
  setUpAll(loadAppFonts);

  _dragTests();
  _reportedTests();
  _interruptedTests();
  _goneTests();
  _givenUpTests();
  _oneStepTests();
  _heldKeyTests();
}

final _track = playerTrack('night', title: 'Night Drive');

/// The track of 4:12 at [seconds].
AudioState _playingAt(int seconds, {int itemId = 1}) => playingAt(
  Duration(seconds: seconds),
  track: _track,
  itemId: itemId,
  length: sampleLength,
);

/// Shows the wide bar at 1:48 of the track.
Future<PlayerHarness> _show(WidgetTester tester) async {
  final harness = PlayerHarness(playing: _playingAt(108));
  await pumpApp(
    tester,
    const PlayerPlace(),
    surface: const Size(1280, 800),
    wrap: (place, _) => UncontrolledProviderScope(
      container: harness.container,
      child: playerApp(place),
    ),
  );
  return harness;
}

/// Has the player report that it is at [seconds] of the entry [itemId].
Future<void> _report(
  WidgetTester tester,
  PlayerHarness harness,
  int seconds, {
  int itemId = 1,
}) async {
  harness.player.report(_playingAt(seconds, itemId: itemId));
  await tester.pump();
}

/// The place on the line for [part] of the track.
Offset _at(WidgetTester tester, double part) {
  final line = tester.getRect(find.byType(Slider));
  return Offset(line.left + line.width * part, line.center.dy);
}

/// Puts a finger on the line and moves it to 3:09, three quarters of it.
Future<TestGesture> _dragToThreeQuarters(WidgetTester tester) async {
  final finger = await tester.startGesture(_at(tester, 0.25));
  for (final part in [0.4, 0.6, 0.75]) {
    await finger.moveTo(_at(tester, part));
    await tester.pump();
  }
  return finger;
}

void _dragTests() {
  testWidgets('a drag shows the place under the finger, whatever the player '
      'reports meanwhile, and sends one seek when it is let go', (
    tester,
  ) async {
    final harness = await _show(tester);
    final finger = await _dragToThreeQuarters(tester);
    expect(find.text('3:09'), findsOneWidget);
    await _report(tester, harness, 112);
    expect(find.text('3:09'), findsOneWidget);

    await finger.moveTo(_at(tester, 0.5));
    await tester.pump();
    expect(harness.player.calls, isEmpty);

    await finger.up();
    await tester.pump();
    expect(harness.player.calls, ['seek 126000']);
    expect(find.text('2:06'), findsOneWidget);
  });
}

void _reportedTests() {
  testWidgets('a position past the end that the player reports is shown as the '
      'length', (tester) async {
    final harness = await _show(tester);
    await _report(tester, harness, 254);
    expect(find.text('4:12'), findsNWidgets(2));
    expect(find.text('4:14'), findsNothing);
  });
}

void _interruptedTests() {
  testWidgets('a drag that the system takes away sends no seek, and the player '
      'is followed again', (tester) async {
    final harness = await _show(tester);
    final finger = await _dragToThreeQuarters(tester);

    await finger.cancel();
    await _report(tester, harness, 120);
    expect(harness.player.calls, isEmpty);
    expect(find.text('2:00'), findsOneWidget);
  });

  testWidgets('a drag that began in one track sends no seek in the next, and '
      'the drag after it does', (tester) async {
    final harness = await _show(tester);
    final finger = await _dragToThreeQuarters(tester);
    await _report(tester, harness, 1, itemId: 2);
    await finger.moveTo(_at(tester, 0.5));
    await finger.up();
    await tester.pump();
    expect(harness.player.calls, isEmpty);
    expect(find.text('0:01'), findsOneWidget);

    final next = await _dragToThreeQuarters(tester);
    await next.up();
    await tester.pump();
    expect(harness.player.calls, ['seek 189000']);
  });
}

void _goneTests() {
  testWidgets('a drag that is going on when the window gets too narrow for the '
      'wide bar sends no seek, and the mini player follows the player', (
    tester,
  ) async {
    final harness = await _show(tester);
    final finger = await _dragToThreeQuarters(tester);

    tester.view.physicalSize = const Size(800, 800);
    await tester.pump();
    expect(find.byType(Slider), findsNothing);
    await _report(tester, harness, 120);
    final line = tester.widget<PrintedLine>(find.byType(PrintedLine));
    expect(line.value, partOfTrack(const Duration(minutes: 2), sampleLength));

    await finger.up();
    await tester.pump();
    expect(harness.player.calls, isEmpty);
  });
}

void _givenUpTests() {
  final ways = <String, Future<void> Function(WidgetTester, TestGesture)>{
    'the system takes away': (_, finger) => finger.cancel(),
    'loses its slider': (tester, _) => tester.pumpWidget(const SizedBox()),
  };
  for (final MapEntry(key: name, value: giveUp) in ways.entries) {
    testWidgets('a drag that $name is cancelled and not released', (
      tester,
    ) async {
      final commands = await showPlayer(tester, playerWith(), width: 1280);
      final finger = await _dragToThreeQuarters(tester);
      expect(commands.calls.last, 'drag 189000');
      commands.calls.clear();

      await giveUp(tester, finger);
      await tester.pump();
      expect(commands.calls, ['cancel seek']);
    });
  }

  testWidgets('a drag after one that the system took away starts anew and is '
      'released', (tester) async {
    final commands = await showPlayer(tester, playerWith(), width: 1280);
    final taken = await _dragToThreeQuarters(tester);
    commands.calls.clear();
    await taken.cancel();
    await tester.pump();

    final next = await _dragToThreeQuarters(tester);
    await next.up();
    await tester.pump();
    expect(commands.calls.take(2), ['cancel seek', 'start seek']);
    expect(commands.calls.skip(commands.calls.length - 2), [
      'drag 189000',
      'release seek',
    ]);
  });
}

Future<void> _focusSlider(WidgetTester tester) async {
  for (var presses = 0; !isSliderFocused() && presses < 20; presses++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
}

void _oneStepTests() {
  testWidgets('a tap on the line sends one seek to its place, and an arrow key '
      'one 5 seconds on', (tester) async {
    final harness = await _show(tester);
    await tester.tapAt(_at(tester, 0.5));
    await tester.pump();
    expect(harness.player.calls, ['seek 126000']);

    await _report(tester, harness, 126);
    await _focusSlider(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(harness.player.calls, ['seek 126000', 'seek 131000']);
  });
}

void _heldKeyTests() {
  testWidgets('a held arrow key moves the shown place with each repeat, and '
      'sends the first place and, once the player is there, the last', (
    tester,
  ) async {
    final harness = await _show(tester);
    final firstSeek = Completer<void>();
    harness.player.seekAnswer = firstSeek.future;
    await _focusSlider(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(find.text('1:53'), findsOneWidget);
    for (final shown in [
      '1:58', '2:03', '2:08', '2:13', '2:18', //
      '2:23', '2:28', '2:33', '2:38', '2:43',
    ]) {
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(find.text(shown), findsOneWidget);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    expect(harness.player.calls, ['seek 113000']);

    firstSeek.complete();
    await tester.pump();
    expect(harness.player.calls, ['seek 113000', 'seek 163000']);
    expect(find.text('2:43'), findsOneWidget);
  });
}
