import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/deletion_history_text.dart';

void main() {
  test('the names of tracks are on one line without those not known, and are '
      'left out where none is', () {
    expect(trackNamesText(['Ember', null, ' ', 'Fern ']), 'Ember, Fern');
    expect(trackNamesText([null, '']), isNull);
    expect(trackNamesText([]), isNull);
  });
}
