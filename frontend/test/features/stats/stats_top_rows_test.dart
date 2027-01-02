// What a row of a top list says of the listening it was ranked by.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/stats_period.dart';

import 'stats_harness.dart';

void main() {
  _noFullPlayTests();
  _timeTests();
}

List<(String, String?, String)> _rows(StatsState state, ItemKind kind) => [
  for (final row in state.topList(kind).rows) (row.name, row.plays, row.detail),
];

void _noFullPlayTests() {
  test('songs heard for ten seconds have a name, a time and no number of '
      'plays', () async {
    // Ten seconds is no play.
    final h = await StatsHarness.create([
      listen(winter(2026, 12, 3, 7), minutes: 12 / 60),
      listen(winter(2026, 12, 3, 8), minutes: 11 / 60, track: 'z1'),
      listen(winter(2026, 12, 3, 9), minutes: 10 / 60, track: 'a1'),
    ]);
    final state = await h.open(StatsFrame.day);

    expect(state.totals['Plays'], '0');
    expect(_rows(state, ItemKind.track), const [
      ('Ember', null, 'Under 1 min'),
      ('Glow', null, 'Under 1 min'),
      ('Fog', null, 'Under 1 min'),
    ]);
    expect(
      [for (final row in state.topList(ItemKind.artist).rows) row.plays],
      [null, null, null],
    );
  });
}

void _timeTests() {
  test('the longer listened stands first, and each row has its time before its '
      'plays', () async {
    // Three plays of an hour, and forty of three minutes.
    final h = await StatsHarness.create([
      for (var i = 0; i < 40; i++)
        listen(winter(2026, 12, 1, 0, i * 5), minutes: 3, track: 'a1'),
      for (var hour = 8; hour < 11; hour++)
        listen(winter(2026, 12, 2, hour), minutes: 60),
    ]);
    final state = await h.open();

    expect(_rows(state, ItemKind.track), const [
      ('Ember', '3 plays', '3 h · 3 plays'),
      ('Fog', '40 plays', '2 h · 40 plays'),
    ]);
    expect(
      [for (final row in state.topList(ItemKind.album).rows) row.time],
      ['3 h', '2 h'],
    );
    expect(state.totals['Plays'], '43');
  });
}
