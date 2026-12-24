import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/rain_drips.dart';
import 'package:frontend/ui/design/rain_layer.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/painted_pixels.dart';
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
  _waterLineTests();
  _dripTests();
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

/// The whole window with its bars, of which the frame's ground is only a part.
Future<PaintedPixels> _look(WidgetTester tester) =>
    PaintedPixels.of(tester, find.byType(WidgetsApp));

void _waterLineTests() {
  for (final (window, bar, miniPlayer) in [
    (_phone, 'the tabs, where nothing plays', 0.0),
    (_desktop, 'the bar', 56.0),
  ]) {
    testWidgets('at ${window.width} px the line of water shows palely in '
        'both inks down to $bar', (tester) async {
      setWindow(tester, window);
      final edge = window.height - (window == _phone ? 56 : 62);
      Future<List<Color>> aboveBar({required bool allowsRain}) async {
        final stage = FrameStage(tester, allowsRain: allowsRain);
        stage.miniPlayer.value = miniPlayer;
        await stage.show();
        await tester.pump(const Duration(seconds: 1));
        final place = Rect.fromLTRB(0, edge - 5, window.width, edge);
        return [
          for (final pixel in (await _look(tester)).pixelsIn(place))
            pixel.color,
        ];
      }

      final wet = await aboveBar(allowsRain: true);
      expect(landingOf(tester), edge);
      await tester.pumpWidget(const SizedBox());
      final dry = await aboveBar(allowsRain: false);
      final color = OsmlTokens.dark.color;
      for (final ink in [OsmlColor.firstInk, OsmlColor.secondInk]) {
        // As pale as rain is behind a text.
        final pale = Color.lerp(color(.background), color(ink), 0.2)!;
        int paleIn(List<Color> pixels) =>
            pixels.where((seen) => colourDistance(seen, pale) < 0.04).length;
        // The ground has a little of the second ink itself.
        expect(paleIn(wet), greaterThan(paleIn(dry)), reason: ink.name);
        final full = wet.where(
          (seen) => colourDistance(seen, color(ink)) < 0.1,
        );
        expect(full, isEmpty, reason: ink.name);
      }
    });
  }
}

void _dripTests() {
  for (final window in [_phone, _desktop]) {
    testWidgets('at ${window.width} px the drips are seen on the two ends of '
        'the bar and nowhere else on it', (tester) async {
      setWindow(tester, window);
      await FrameStage(tester, allowsRain: true).show();
      // Both ends drip at first, and neither does from 2.6 to 4.8 seconds.
      await tester.pump(const Duration(seconds: 1));
      final wet = await _look(tester);
      await tester.pump(const Duration(milliseconds: 2500));
      final dry = await _look(tester);

      final edge = landingOf(tester)!;
      bool looksTheSame(double left, double right) {
        final part = Rect.fromLTRB(left, edge, right, window.height);
        return listEquals(wet.bytesIn(part), dry.bytesIn(part));
      }

      const end = 36.0;
      final width = window.width;
      expect(looksTheSame(0, end), isFalse, reason: 'left end');
      expect(looksTheSame(width - end, width), isFalse, reason: 'right end');
      expect(looksTheSame(end, width - end), isTrue, reason: 'middle');
    });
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
  for (final window in [_phone, _desktop]) {
    testWidgets('at ${window.width} px no frame is asked for while a sheet is '
        'open, neither for the rain nor for a drip; after it has closed both '
        'go on', (tester) async {
      setWindow(tester, window);
      final stage = FrameStage(tester, allowsRain: true);
      await stage.show();
      await expectBothFall(tester);

      final sheet = await stage.openSheet();
      await tester.binding.delayed(rainRound);
      expect(tester.binding.hasScheduledFrame, isFalse);

      sheet.leave();
      await tester.pumpAndSettle();
      await expectBothFall(tester);
    });
  }
}
