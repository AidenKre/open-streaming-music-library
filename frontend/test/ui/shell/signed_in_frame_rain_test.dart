import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/shell/app_frame.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';
import 'package:frontend/ui/widgets/full_player.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/painted_parts.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/pump_app.dart';
import '../../helpers/signed_in_app.dart';
import 'frame_rain.dart';
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// The ground, the rain and the motion behind the old pages.
void main() {
  _stage = SignedInStage();
  _settingTests();
  _sheetTests();
  _dialogTests();
  _groundTests();
  _oldPageTests();
}

Future<void> _turn(
  WidgetTester tester,
  Setting<bool> setting, {
  required bool on,
}) async {
  unawaited(scopeOf(tester).read(settingsProvider.notifier).set(setting, on));
  await tester.pumpAndSettle();
}

void _settingTests() {
  testWidgets('the rain setting stops the rain alone and reduce motion all '
      'that moves, and both let it go on, with no new sign-in and the same '
      'page open', (tester) async {
    await _stage.show(tester, home: signInGate());
    final home = tester.element(find.byType(HomePage));
    void expectAllowed({required bool rain, required bool motion}) {
      expect(isRaining(tester), rain, reason: 'rain');
      final frame = tester.element(find.byType(AppFrame));
      expect(OsmlMotion.allowedOf(frame), motion, reason: 'motion');
    }

    expectAllowed(rain: true, motion: true);

    await _turn(tester, Setting.rain, on: false);
    expectAllowed(rain: false, motion: true);
    await _turn(tester, Setting.rain, on: true);
    expectAllowed(rain: true, motion: true);

    await _turn(tester, Setting.reduceMotion, on: true);
    expectAllowed(rain: false, motion: false);
    await _turn(tester, Setting.reduceMotion, on: false);
    expectAllowed(rain: true, motion: true);

    expect(tester.element(find.byType(HomePage)), same(home));
    expect(_stage.session.calls, ['start', 'activated']);
    await teardownTree(tester);
  });

  testWidgets('things move in a panel and in a question of the app only while '
      'reduce motion is off', (tester) async {
    await _stage.show(tester);
    await _expectAbovePage(tester, motion: true);
    await _turn(tester, Setting.reduceMotion, on: true);
    await _expectAbovePage(tester, motion: false);
    await teardownTree(tester);
  });
}

/// Opens a panel from Home and after it a question, and closes each again.
Future<void> _expectAbovePage(
  WidgetTester tester, {
  required bool motion,
}) async {
  const inPanel = ValueKey('in the panel');
  final panel = find.byKey(inPanel);
  unawaited(
    showPanel<void>(
      tester.element(find.byType(HomePage)),
      builder: (_) => const SizedBox(key: inPanel),
    ),
  );
  await tester.pumpAndSettle();
  expect(OsmlMotion.allowedOf(tester.element(panel)), motion, reason: 'panel');
  Navigator.pop(tester.element(panel));
  await tester.pumpAndSettle();

  final prompt = ConfirmPrompt(
    title: 'Clear',
    body: 'Clear the whole queue?',
    confirmLabel: 'Clear all',
    onConfirm: () {},
    onCancel: () {},
  );
  final prompts = scopeOf(tester).read(promptCommandsProvider)..publish(prompt);
  await tester.pumpAndSettle();
  final question = tester.element(find.text(prompt.body));
  expect(OsmlMotion.allowedOf(question), motion, reason: 'question');
  prompts.cancel(prompt);
  await tester.pumpAndSettle();
}

void _sheetTests() {
  testWidgets('neither the rain nor a drip is painted behind an item menu or '
      'the full player; after each has closed both go on', (tester) async {
    await _stage.show(tester);
    Future<void> expectBothRest() async =>
        expect(await paintsOfRain(tester), (rain: 0, drips: 0));

    await tapFrameTab(tester, 'Search');
    await typeSearch(tester, 'Streaming');
    await tester.longPress(find.text('Streaming Artist').first);
    await tester.pumpAndSettle();
    expect(find.text('Play Next'), findsOneWidget);
    await expectBothRest();
    await tester.tapAt(const Offset(10, 10)); // the barrier
    await tester.pumpAndSettle();
    expect(find.text('Play Next'), findsNothing);
    await expectBothFall(tester);

    await _stage.play(tester);
    await tester.tap(find.byType(MiniPlayerSection));
    await tester.pumpAndSettle();
    expect(find.byType(FullPlayer), findsOneWidget);
    await expectBothRest();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(FullPlayer), findsNothing);
    await expectBothFall(tester);
    await teardownTree(tester);
  });
}

void _dialogTests() {
  testWidgets('neither the rain nor a drip is painted behind an old dialog, '
      'which lies over the whole app; after it has closed both go on', (
    tester,
  ) async {
    await _stage.show(tester);
    unawaited(
      showDialog<void>(
        context: tester.element(find.byType(HomePage)),
        builder: (_) => const Text('an old question'),
      ),
    );
    await tester.pumpAndSettle();
    final dialog = find.text('an old question');
    expect(dialog, findsOneWidget);
    expect(await paintsOfRain(tester), (rain: 0, drips: 0));

    Navigator.pop(tester.element(dialog));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    await expectBothFall(tester);
    await teardownTree(tester);
  });
}

void _groundTests() {
  testWidgets('all tabs stand on one ground, and neither going to another tab '
      'nor scrolling an old page paints it again', (tester) async {
    await _stage.addZedSongs();
    await _stage.show(tester);
    expect(frameGround, findsOneWidget);
    final ground = tester.renderObject(frameGround);
    final artist = find.text('Zed Artist 1');

    final paints = await paintsDuring(tester, frameGround, () async {
      await tapFrameTab(tester, 'Library');
      final before = tester.getTopLeft(artist).dy;
      await tester.drag(find.byType(ArtistsBrowsePage), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(artist).dy, lessThan(before - 50));
      await tapFrameTab(tester, 'Search');
      await tapFrameTab(tester, 'Home');
    });

    expect(paints, 0);
    expect(tester.renderObject(frameGround), same(ground));
    await teardownTree(tester);
  });
}

void _oldPageTests() {
  testWidgets('the rain is seen in the top bar, over the ground, and an old '
      'page hides it', (tester) async {
    await _stage.show(tester);
    Future<PaintedPixels> look() =>
        PaintedPixels.of(tester, find.byType(MaterialApp));
    final first = await look();
    await tester.pump(const Duration(milliseconds: 500));
    final later = await look();
    bool looksTheSame(Rect area) =>
        listEquals(first.bytesIn(area), later.bytesIn(area));

    final topBar = tester.getRect(find.byType(CompactTopBar));
    final page = Rect.fromLTRB(0, topBar.bottom, 390, topOfFrameBottom(tester));
    expect(page.height, greaterThan(600));
    expect(looksTheSame(page), isTrue, reason: 'the page moves');
    expect(looksTheSame(topBar), isFalse, reason: 'no rain is seen');
    await teardownTree(tester);
  });
}
