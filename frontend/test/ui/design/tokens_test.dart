import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tokens.dart';

void main() {
  test('each distance is larger than the one before', () {
    final distances = OsmlSpace.values.map(OsmlTokens.dark.space).toList();

    expect(distances.first, isPositive);
    expect(distances, distances.toSet().toList()..sort());
  });

  test('each type step is larger than the one before', () {
    final sizes = [
      for (final step in OsmlType.values) OsmlTokens.dark.type(step).fontSize!,
    ];

    expect(sizes.first, isPositive);
    expect(sizes, sizes.toSet().toList()..sort());
  });

  test('no type step sets a colour, each sets its weight and line height', () {
    for (final step in OsmlType.values) {
      final style = OsmlTokens.dark.type(step);

      expect(style.color, isNull, reason: step.name);
      expect(style.fontWeight, isNotNull, reason: step.name);
      expect(style.height, isNotNull, reason: step.name);
    }
  });
}
