import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tokens.dart';

void main() {
  _stepTests();
  _exportTests();
}

void _stepTests() {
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

/// A public number declared at the top level or as a static member.
final _exportedNumber = RegExp(
  r'^(?:[ \t]+static[ \t]+)?(?:(?:static|const|final|late|var)[ \t]+)*'
  r'(?:(?:double|int|num)\??[ \t]+(?:get[ \t]+)?[a-zA-Z]\w*'
  r'|(?<=(?:const|final|var)[ \t])[a-zA-Z]\w*[ \t]*=[ \t]*-?\.?\d)',
  multiLine: true,
);

void _exportTests() {
  test('ui/design gives features named steps only: no public number and '
      'no ThemeData', () {
    for (final leak in [
      'const double gap = 8;',
      'const gap = 8;',
      'double get gap => 8;',
      '  static const double gap = 8;',
      '  static const gap = 8;',
      '  static double get gap => 8;',
    ]) {
      expect(_exportedNumber.hasMatch(leak), isTrue, reason: leak);
    }
    for (final fine in [
      '  final double md;',
      'const _cap = 1.3;',
      '  static const _cap = 1.3;',
      '    const gap = 8;',
      'const dark = OsmlTokens(',
    ]) {
      expect(_exportedNumber.hasMatch(fine), isFalse, reason: fine);
    }

    final files = Directory(
      'lib/ui/design',
    ).listSync(recursive: true).whereType<File>().toList();
    expect(files, isNotEmpty);
    for (final file in files) {
      final source = file.readAsStringSync();
      expect(
        _exportedNumber.allMatches(source).map((m) => m[0]),
        isEmpty,
        reason: file.path,
      );
      expect(
        source,
        isNot(matches(RegExp(r'ThemeData|flutter/(material|cupertino)'))),
        reason: file.path,
      );
    }
  });
}
