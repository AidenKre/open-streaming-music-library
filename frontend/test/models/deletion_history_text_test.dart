import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/deletion_history_text.dart';

void main() {
  test('the names of tracks are on one line without those not known, and are '
      'left out where none is', () {
    expect(trackNamesText(['Ember', null, ' ', 'Fern ']), 'Ember, Fern');
    expect(trackNamesText([null, '']), isNull);
    expect(trackNamesText([]), isNull);
  });

  test('up to five tracks are all named, and of more the first four and how '
      'many are not', () {
    List<String> titles(int count) => [for (var i = 1; i <= count; i++) 'T$i'];
    expect(trackNamesText(titles(4)), 'T1, T2, T3, T4');
    expect(trackNamesText(titles(5)), 'T1, T2, T3, T4, T5');
    expect(trackNamesText(titles(6)), 'T1, T2, T3, T4 and 2 more');
    expect(trackNamesText(titles(100)), 'T1, T2, T3, T4 and 96 more');
    expect(trackNamesText(titles(1005)), 'T1, T2, T3, T4 and 1,001 more');
  });

  test('of more than five tracks, those without a known title are among the '
      'ones not named', () {
    expect(
      trackNamesText([null, 'A', ' ', 'B', 'C', 'D', 'E']),
      'A, B, C, D and 3 more',
    );
    expect(trackNamesText([null, 'A', null, null, null, null]), 'A and 5 more');
    expect(trackNamesText(List.filled(6, null)), isNull);
  });
}
