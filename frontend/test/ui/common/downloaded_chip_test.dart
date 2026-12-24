import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/downloaded_chip.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import '../design/print_piece.dart';

final _chip = find.byType(DownloadedChip);

void main() {
  setUpAll(loadAppFonts);

  _valueTests();
}

void _valueTests() {
  for (final isOn in [false, true]) {
    testWidgets('a press on a chip that is ${isOn ? 'on' : 'off'} is reported '
        'once and changes nothing until the caller changes the value', (
      tester,
    ) async {
      var presses = 0;
      Future<void> show({required bool isOn}) => pumpPiece(
        tester,
        DownloadedChip(isOn: isOn, onTap: () => presses++),
        width: 390,
      );
      await show(isOn: isOn);
      _expectShown(tester, isOn: isOn);
      final before = await paintingOf(tester);

      await tester.tap(_chip);
      await tester.pump();
      expect(presses, 1);
      _expectShown(tester, isOn: isOn);
      expect((await paintingOf(tester)).looksLike(before), isTrue);

      await show(isOn: !isOn);
      _expectShown(tester, isOn: !isOn);
      expect((await paintingOf(tester)).looksLike(before), isFalse);
      expect(presses, 1, reason: 'a change by the caller is no press');
    });
  }
}

void _expectShown(WidgetTester tester, {required bool isOn}) {
  expect(typedIn(tester, _chip), isOn ? '[√]Downloaded' : '[]Downloaded');
  expect(spokenLabels(tester), ['Downloaded']);
  expect(
    spokenNode('Downloaded'),
    isSemantics(hasCheckedState: true, isChecked: isOn, hasTapAction: true),
  );
}
