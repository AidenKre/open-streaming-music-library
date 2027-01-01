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

/// The first two artists or albums on the screen, the menu that is open, or
/// what the page says without any.
String _shown(WidgetTester tester) {
  if (find.byType(Sheet).evaluate().isNotEmpty) {
    return 'the menu of ${spokenOnOpening()}';
  }
  final spoken = spokenLabels(tester);
  final rows = spoken.where((it) => RegExp('^(Artist|Album), ').hasMatch(it));
  return rows.isEmpty
      ? spoken.firstWhere((it) => it.startsWith('No '))
      : rows.take(2).join('; ');
}

const _everyArtist =
    'Artist, Halcyon Pier, 6 albums, 54 tracks · 194 min; '
    'Artist, Lantern Coast, 3 albums, 28 tracks · 105 min';

void _runTests() {
  for (final (name, shots) in [
    (
      'library_tabs',
      [
        _everyArtist,
        'Album, White Room, Mira Velde; Album, Signal Fires, Halcyon Pier',
        'Album, Cinder Road, Oda Brink; Album, Dial Tone, The Quiet Engines',
        'the menu of Cinder Road',
      ],
    ),
    (
      'library_search',
      [
        'Album, Northbound Light, Tessel Grey; '
            'Album, Harbour Lights, Halcyon Pier',
        'No results for “quasar”.',
        'Album, White Room, Mira Velde; Album, Signal Fires, Halcyon Pier',
      ],
    ),
    (
      'library_downloaded',
      [
        allOf(contains('Halcyon Pier, 6 albums, 19 tracks'), contains('; ')),
        _everyArtist,
      ],
    ),
    (
      'library_offline',
      [contains('Halcyon Pier, 6 albums, 19 tracks'), _everyArtist],
    ),
  ]) {
    testWidgets('the scripted run $name shows each of its states', (
      tester,
    ) async {
      expect(await shotsOfRun(tester, name, () => _shown(tester)), shots);
    });
  }
}
