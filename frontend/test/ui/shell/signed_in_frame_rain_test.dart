import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/shell/app_frame.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';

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
