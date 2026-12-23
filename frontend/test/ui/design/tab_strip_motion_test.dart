import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/tab_strip.dart';

import '../../helpers/app_fonts.dart';
import 'choosing.dart';
import 'print_piece.dart';

void main() {
  setUpAll(loadAppFonts);

  for (final allowed in [true, false]) {
    testWidgets('a strip ${allowed ? 'glides' : 'goes at once'} to the tab '
        'that becomes the chosen one while motion is '
        '${allowed ? '' : 'not '}allowed', (tester) async {
      Future<double> show(String chosen) async {
        await pumpPiece(
          tester,
          OsmlMotion(
            allowed: allowed,
            child: TabStrip<String>(
              margin: 14,
              tabs: const [
                StripTab('a', label: 'Artists'),
                StripTab('b', label: 'Albums'),
                StripTab('c', label: 'Singles'),
              ],
              chosen: chosen,
              onChosen: (_) {},
            ),
          ),
          width: 200,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        return tester.getRect(targetNamed('Singles')).right;
      }

      final before = await show('a');
      final onTheWay = await show('c');
      await tester.pumpAndSettle();
      final after = tester.getRect(targetNamed('Singles')).right;

      expect(after, closeTo(pieceMargin + 200 - 14, 0.5));
      expect(onTheWay, allowed ? inExclusiveRange(after, before) : after);
    });
  }
}
