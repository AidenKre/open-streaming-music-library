import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/panel_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

/// The line of the numbers and the first two albums on the screen, or the menu
/// that is open.
String _shown(WidgetTester tester) {
  if (find.byType(Sheet).evaluate().isNotEmpty) {
    return 'the menu of ${spokenOnOpening()}';
  }
  final spoken = spokenLabels(tester);
  return [
    spoken.firstWhere(RegExp(r'^\d+ (albums|tracks) · ').hasMatch),
    ...spoken.where((it) => it.startsWith('Album, ')).take(2),
  ].join('; ');
}

void _runTests() {
  testWidgets('the scripted run opens all albums, orders them, goes back and '
      'opens the menu of a single', (tester) async {
    expect(await shotsOfRun(tester, 'artist_page', () => _shown(tester)), [
      startsWith('5 albums · 7 singles · 56 tracks · 202 min; Album, Salt and'),
      startsWith('5 albums · 49 tracks · oldest first; Album, Salt and'),
      startsWith('5 albums · 49 tracks · by title; Album, Night Glass'),
      startsWith('5 albums · 7 singles · 56 tracks · 202 min; Album, Salt and'),
      'the menu of Tin Lantern',
    ]);
  });

  testWidgets('the scripted run offline counts only what is on the device', (
    tester,
  ) async {
    final [overview, tracks] = await shotsOfRun(
      tester,
      'artist_offline',
      () => _shown(tester),
    );
    expect(overview, contains(' · 0 singles · '));
    expect(tracks, contains(' · album by album'));
    // As many tracks as the overview says.
    final count = RegExp(r'(\d+) tracks').firstMatch(overview)!.group(1);
    expect(count, isNot('56'));
    expect(tracks, startsWith('$count tracks · '));
  });
}
