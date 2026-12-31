import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/playing_bars.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../design/motion_stage.dart';

/// How many marks high each bar stands.
Future<List<int>> _heights(WidgetTester tester) async {
  final pixels = await stagePixels(tester);
  final ground = OsmlTokens.dark.color(.background);
  final place = tester.getRect(find.byType(PlayingBars));

  int heightOf(int bar) {
    final left = place.left + 0.5 + 5 * bar;
    final top = [for (var y = 0.0; y < place.height; y++) y].firstWhere(
      (y) => pixels.inkOn(ground, Rect.fromLTWH(left, place.top + y, 5, 1)) > 0,
    );
    // The mark on top of a bar of one begins 14 pixels below the top.
    return 1 + ((14 - top) / 4).round();
  }

  return [for (var bar = 0; bar < 3; bar++) heightOf(bar)];
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the bars rise and fall as fast as the approved ones', (
    tester,
  ) async {
    await tester.pumpWidget(const MotionStage(child: PlayingBars()));
    await tester.pump();

    final heights = [await _heights(tester)];
    for (var picture = 1; picture < 4; picture++) {
      await tester.pump(const Duration(milliseconds: 1300));
      heights.add(await _heights(tester));
    }

    // Read from the approved pictures at 0, 1.3, 2.6 and 3.9 seconds.
    expect(heights, [
      [3, 4, 1],
      [1, 2, 2],
      [4, 1, 3],
      [1, 3, 4],
    ]);
  });
}
