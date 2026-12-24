import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/rain_drips.dart';
import 'package:frontend/ui/design/rain_layer.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/painted_parts.dart';
import 'app_frame_stage.dart';
import 'frame_rain.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

/// What stands at the bottom of a frame: the heights of a banner, of the bar of
/// the page, which is null without one, and of the mini player.
typedef _Bottom = ({double banner, double? pageBar, double miniPlayer});

const _Bottom _plain = (banner: 0, pageBar: null, miniPlayer: 56);
const _Bottom _withBanner = (banner: 58, pageBar: null, miniPlayer: 56);
const _Bottom _withPageBar = (banner: 0, pageBar: 126, miniPlayer: 56);
const _Bottom _withBoth = (banner: 58, pageBar: 126, miniPlayer: 56);
const _Bottom _withoutPlayer = (banner: 0, pageBar: null, miniPlayer: 0);

void main() {
  setUpAll(loadAppFonts);

  _landingTests();
  _keyboardTests();
  _panelTests();
}

void _landingTests() {
  // Each edge is above a safe area of 34. The tabs are 56 high, and the bar of
  // a wide frame 62.
  for (final (window, where, steps) in [
    (
      _phone,
      'the highest of the banners and bars',
      [
        (_plain, 698.0),
        (_withBanner, 640.0),
        (_withBoth, 570.0),
        (_withPageBar, 628.0),
        (_withoutPlayer, 754.0),
        (_plain, 698.0),
      ],
    ),
    (
      _desktop,
      'the bar, past which the banners stand',
      [
        (_plain, 704.0),
        (_withBanner, 704.0),
        (_withBoth, 640.0),
        (_withPageBar, 640.0),
        (_plain, 704.0),
      ],
    ),
  ]) {
    testWidgets('at ${window.width} px the rain lands on $where and drips from '
        'there to the bottom, also after one has come or gone; the ground and '
        'the rain keep the size of the window', (tester) async {
      const safeArea = EdgeInsets.only(bottom: 34);
      setWindow(tester, window, safeArea: safeArea);
      final stage = FrameStage(tester, banners: [0], allowsRain: true);
      await stage.show();
      expect(isRaining(tester), isTrue);
      _expectInks(tester);

      for (final (index, (bottom, edge)) in steps.indexed) {
        stage.banners.single.value = bottom.banner;
        stage.selectBar.value = bottom.pageBar;
        stage.miniPlayer.value = bottom.miniPlayer;
        await tester.pumpAndSettle();

        final reason = 'step $index';
        expect(isRaining(tester), isTrue, reason: reason);
        expect(landingOf(tester), closeTo(edge, 0.01), reason: reason);
        expect(
          tester.getRect(frameDrips),
          rectMoreOrLessEquals(
            Rect.fromLTRB(0, edge, window.width, window.height),
            epsilon: 0.01,
          ),
          reason: reason,
        );
        _expectAsLargeAs(tester, window, reason: reason);
      }
      if (window == _phone) {
        // The left end of the tabs lies below the drips.
        expect(await stage.pressAt(const Offset(12, 760)), ['tab home']);
      }
    });
  }
}

/// The two inks and the page colour of the dark theme, each in its own place.
void _expectInks(WidgetTester tester) {
  final color = OsmlTokens.dark.color;
  final inks = (color(.firstInk), color(.secondInk), color(.background));
  final rain = tester.widget<RainLayer>(frameRain);
  final drips = tester.widget<RainDrips>(frameDrips);
  expect((rain.firstInk, rain.secondInk, rain.background), inks);
  expect((drips.firstInk, drips.secondInk, drips.background), inks);
}

void _expectAsLargeAs(WidgetTester tester, Size window, {String? reason}) {
  for (final part in [frameGround, frameRain]) {
    expect(tester.getRect(part), Offset.zero & window, reason: reason);
  }
}

void _keyboardTests() {
  testWidgets('a keyboard that comes up leaves the ground and the rain as '
      'large as the window', (tester) async {
    setWindow(tester, _phone);
    final stage = FrameStage(tester, allowsRain: true);
    await stage.show();
    _expectAsLargeAs(tester, _phone);

    setWindow(tester, _phone, keyboard: 300);
    await tester.pumpAndSettle();

    expect(stage.placeOf('page').bottom, 544);
    _expectAsLargeAs(tester, _phone);
  });
}

void _panelTests() {
  // After this time the rain and the drips begin again.
  const round = Duration(seconds: 20);

  for (final window in [_phone, _desktop]) {
    testWidgets('at ${window.width} px no frame is asked for while a sheet is '
        'open, neither for the rain nor for a drip; after it has closed both '
        'go on', (tester) async {
      setWindow(tester, window);
      final stage = FrameStage(tester, allowsRain: true);
      await stage.show();
      Future<void> letItRain() async {
        for (var past = Duration.zero; past < round; past += _rainStep) {
          await tester.pump(_rainStep);
        }
      }

      Future<void> expectBothFall() async {
        for (final part in [frameRain, frameDrips]) {
          final paints = await paintsDuring(tester, part, letItRain);
          expect(paints, greaterThan(0), reason: '$part');
        }
      }

      await expectBothFall();

      final sheet = await stage.openSheet();
      await tester.binding.delayed(round);
      expect(tester.binding.hasScheduledFrame, isFalse);

      sheet.leave();
      await tester.pumpAndSettle();
      await expectBothFall();
    });
  }
}

/// How long the rain shows one picture.
const _rainStep = Duration(milliseconds: 100);
