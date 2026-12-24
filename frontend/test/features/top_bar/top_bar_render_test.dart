import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/top_bar/top_bar.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/sample_bell.dart';
import '../../ui/design/print_piece.dart' show linesOf;
import 'fake_top_bar.dart';

void main() {
  setUpAll(loadAppFonts);
  _renderTests();
}

/// Where the approved pages have the left edge of the bell, the button and the
/// words of the connection. Where there is no button its room is free.
///
/// No approved page shows the bar before the first sync: there the words end
/// where they end with a number, and the button is as far from them.
const _approved = <String, (double, Rect?, Map<String, Offset>)>{
  'online': (752.8, _besideCount, _withCount),
  'busy': (752.8, _besideCount, _withCount),
  'online_not_counted': (
    854.8,
    Rect.fromLTWH(950.8, 8, 201.2, 44),
    {'online': Offset(1186, 22)},
  ),
  'offline': (813.6, _downloaded, {'offline': Offset(1177, 22)}),
  'offline_nothing_downloaded': (
    813.6,
    _downloaded,
    {'offline': Offset(1177, 22)},
  ),
  'empty_library': (
    770.8,
    null,
    {'online': Offset(1102, 22), '0 tracks': Offset(1168, 22)},
  ),
};

const _besideCount = Rect.fromLTWH(848.8, 8, 201.2, 44);
const _withCount = {'online': Offset(1084, 22), '219 tracks': Offset(1150, 22)};
const _downloaded = Rect.fromLTWH(909.6, 8, 233.4, 44);

void _renderTests() {
  for (final theme in osmlThemes.keys) {
    for (final name in topBarSamples.keys) {
      testWidgets(
        'the wide top bar, ${name.replaceAll('_', ' ')}, has its bell, its '
        'button and its words where they were approved, $theme',
        (tester) => _drawBar(tester, name, theme),
      );
    }
  }
}

Future<void> _drawBar(WidgetTester tester, String name, String theme) =>
    captureRenders(
      tester,
      page: 'top_bar',
      state: '${name}_$theme',
      widths: const [1280],
      height: 800,
      builder: (_) => _bar(name, osmlThemes[theme]!),
      beforeCapture: (tester) async {
        await tester.pumpAndSettle();
        _expectAsApproved(tester, name);
        if (topBarSamples[name]!.shuffle?.offReason != null) {
          await _pointAtButton(tester);
        }
        expect(tester.takeException(), isNull);
      },
    );

Widget _bar(String name, OsmlTokens tokens) => ProviderScope(
  overrides: topBarFakes(topBarSamples[name]!),
  child: osmlApp(
    tokens,
    Align(
      alignment: .topCenter,
      child: WideTopBar(
        tab: .home,
        onPressTab: (_) {},
        markLettering: 'aiden music',
        markLabel: 'Aiden Music',
        actions: const [],
        bell: const SizedBox(width: 84, child: SampleBell(count: 3)),
        shuffleButton: const ShuffleLibraryButton(),
        connection: const ConnectionText(),
      ),
    ),
  ),
);

/// Shows why the button is off.
Future<void> _pointAtButton(WidgetTester tester) async {
  final button = tester.getCenter(find.byType(ShuffleLibraryButton));
  final mouse = await mouseAt(tester, button);
  addTearDown(mouse.removePointer);
  await tester.pumpAndSettle();
}

void _expectAsApproved(WidgetTester tester, String name) {
  final (bell, button, words) = _approved[name]!;
  expect(
    tester.getRect(find.byType(SampleBell)).left,
    closeTo(bell, 1.5),
    reason: 'the bell',
  );

  final shown = find.descendant(
    of: find.byType(ShuffleLibraryButton),
    matching: find.byType(Button),
  );
  if (button == null) {
    expect(shown, findsNothing);
  } else {
    expect(
      tester.getRect(shown),
      rectMoreOrLessEquals(button, epsilon: 1.5),
      reason: 'the button',
    );
  }

  final lines = linesOf(tester, find.byType(WideTopBar));
  for (final MapEntry(key: text, value: at) in words.entries) {
    final line = lines.singleWhere((line) => line.text == text);
    expect(line.rect.topLeft, within(distance: 1.5, from: at), reason: text);
  }
}
