import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/dotted_line.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/rule.dart';

import '../../helpers/app_fonts.dart';
import 'print_piece.dart';

const _yellow = Color(0xFFFFFF00);

/// Lines that a page has many of or paints often, before and after something
/// has them painted again.
const _lines = <String, (Widget, Widget)>{
  'rule': (Rule(color: .borderStrong), Rule(color: .borderStrong)),
  'dotted line': (DottedLine(ink: _yellow), DottedLine(ink: _yellow)),
  'progress bar at a new value': (
    ProgressBar(label: 'Downloading', value: 0.4, look: .typed),
    ProgressBar(label: 'Downloading', value: 0.5, look: .typed),
  ),
  'progress bar without a value': (
    ProgressBar(label: 'Downloading', value: null),
    ProgressBar(label: 'Downloading', value: null),
  ),
};

void main() {
  setUpAll(loadAppFonts);

  _repaintTests();
}

void _repaintTests() {
  for (final MapEntry(key: name, value: (before, after)) in _lines.entries) {
    testWidgets('a $name that is painted again lays out no mark again', (
      tester,
    ) async {
      Future<Painting> paint(Widget line) async {
        await pumpPiece(tester, line, width: 200, tokens: plainInks);
        return paintingOf(tester);
      }

      await paint(before);
      var laidOut = 0;
      void count(ObjectEvent event) {
        if (event is ObjectCreated && event.object is TextPainter) laidOut++;
      }

      FlutterMemoryAllocations.instance.addListener(count);
      addTearDown(
        () => FlutterMemoryAllocations.instance.removeListener(count),
      );
      await tester.pumpWidget(const SizedBox());
      final again = await paint(after);

      expect(again.boundsOf(yellowInk) ?? again.boundsOf(blueInk), isNotNull);
      expect(laidOut, 0);
    });
  }
}
