import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/facts_text.dart';

void main() {
  test('the known facts are joined in order, without null and blank ones', () {
    expect(joinKnownFacts(['Ann', null, '', ' ', 'Air']), 'Ann · Air');
    expect(joinKnownFacts([null, 'Air']), 'Air');
  });

  test('no known fact is null', () {
    expect(joinKnownFacts([]), isNull);
    expect(joinKnownFacts([null, '', ' ']), isNull);
  });
}
