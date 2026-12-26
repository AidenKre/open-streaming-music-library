import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/new_images.dart';
import 'app_frame_stage.dart';

const _keyboard = 336.0;

/// The page above a banner of 40 pixels, the mini player and the tabs, which
/// are 56 high each, and the safe area of 34.
const _pageAtRest = Rect.fromLTRB(0, 0, 390, 658);

/// The page above the keyboard.
const _pageTypedIn = Rect.fromLTRB(0, 0, 390, 508);

void main() {
  setUpAll(loadAppFonts);

  _risingTests();
  _closingTests();
  _fallingTests();
}

Future<FrameStage> _showFrame(WidgetTester tester) async {
  final stage = FrameStage(tester, banners: [40]);
  _setKeyboard(tester, 0);
  await stage.show();
  expect(stage.placeOf('page'), _pageAtRest);
  return stage;
}

void _setKeyboard(WidgetTester tester, double height) => setWindow(
  tester,
  const Size(390, 844),
  safeArea: const EdgeInsets.only(bottom: 34),
  keyboard: height,
);

/// Draws one step of the keyboard's way, and what the frame makes of the
/// heights that it measured in it.
Future<void> _slideTo(WidgetTester tester, double height) async {
  _setKeyboard(tester, height);
  await tester.pump();
  await tester.pump();
}

Future<void> _typeInPage(WidgetTester tester, FrameStage stage) async {
  stage.focus.requestFocus();
  await _slideTo(tester, _keyboard);
  expect(stage.placeOf('page'), _pageTypedIn);
}

void _risingTests() {
  testWidgets('a keyboard that slides in under an open sheet moves the sheet '
      'only up, and the page behind keeps its place and its picture', (
    tester,
  ) async {
    final stage = await _showFrame(tester);
    await stage.showPanelAt(.centred);
    expect(stage.placeOf('done').bottom, 399);
    final imagesMade = countNewImages();

    for (final (height, sheetBottom) in const [
      (1.0, 399.0),
      (40.0, 399.0),
      (120.0, 399.0),
      (236.0, 354.0),
      (_keyboard, 304.0),
    ]) {
      await _slideTo(tester, height);
      expect(stage.placeOf('done').bottom, sheetBottom, reason: '$height');
      expect(stage.placeOf('page'), _pageAtRest, reason: '$height');
    }
    expect(imagesMade(), 0);
  });
}

void _closingTests() {
  Future<FrameStage> closeWithKeyboardUp(WidgetTester tester) async {
    final stage = await _showFrame(tester);
    await stage.showPanelAt(.centred);
    await _slideTo(tester, _keyboard);
    await tester.binding.handlePopRoute();
    await tester.pump();
    return stage;
  }

  testWidgets('after a sheet has closed the page keeps its place while the '
      'keyboard of that sheet slides out, and ends at the next one', (
    tester,
  ) async {
    final stage = await closeWithKeyboardUp(tester);
    for (final height in [_keyboard, 200.0, 1.0, 0.0]) {
      await _slideTo(tester, height);
      expect(stage.placeOf('page'), _pageAtRest, reason: '$height');
    }
    await _typeInPage(tester, stage);
  });

  testWidgets('a field of the page that takes over the keyboard of a closed '
      'sheet has the page end at that keyboard', (tester) async {
    final stage = await closeWithKeyboardUp(tester);
    expect(stage.placeOf('page'), _pageAtRest);
    expect(await stage.takesFocus('pause'), isTrue);
    expect(stage.placeOf('page'), _pageAtRest);
    await _typeInPage(tester, stage);
  });
}

void _fallingTests() {
  testWidgets('a sheet opened while the page is typed in comes down with the '
      'keyboard to the tabs and no lower, and gives the keyboard back', (
    tester,
  ) async {
    final stage = await _showFrame(tester);
    await _typeInPage(tester, stage);

    await stage.showPanelAt(.bottom);
    expect(stage.placeOf('done').bottom, 508);
    expect(stage.placeOf('page'), _pageAtRest);
    final imagesMade = countNewImages();

    for (final (height, sheetBottom) in const [
      (200.0, 644.0),
      (60.0, 754.0),
      (1.0, 754.0),
      (0.0, 754.0),
    ]) {
      await _slideTo(tester, height);
      expect(stage.placeOf('done').bottom, sheetBottom, reason: '$height');
      expect(stage.placeOf('page'), _pageAtRest, reason: '$height');
    }
    expect(imagesMade(), 0);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(stage.focus.hasPrimaryFocus, isTrue);
    await _slideTo(tester, _keyboard);
    expect(stage.placeOf('page'), _pageTypedIn);
  });
}
