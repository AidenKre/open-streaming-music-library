import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tokens.dart';

void main() {
  _colourTests();
  _stepTests();
  _exportTests();
}

void _colourTests() {
  test('dark colours are the overprint inks', () {
    final c = OsmlTokens.dark.colors;

    expect(
      {
        'background': c.background,
        'panel': c.panel,
        'panelAlt': c.panelAlt,
        'selection': c.selection,
        'border': c.border,
        'borderStrong': c.borderStrong,
        'text': c.text,
        'textMuted': c.textMuted,
        'textInverse': c.textInverse,
        'accent': c.accent,
        'accent2': c.accent2,
        'accentPlate': c.accentPlate,
        'accent2Plate': c.accent2Plate,
        'tap': c.tap,
        'error': c.error,
        'success': c.success,
        'warning': c.warning,
      },
      const {
        'background': Color(0xFF09090B),
        'panel': Color(0xFF101014),
        'panelAlt': Color(0xFF18181E),
        'selection': Color(0xFF1A1E2C),
        'border': Color(0xFF33343E),
        'borderStrong': Color(0xFF6A6B7A),
        'text': Color(0xFFDAD7D0),
        'textMuted': Color(0xFF9A98A2),
        'textInverse': Color(0xFF09090B),
        'accent': Color(0xFF7898D4),
        'accent2': Color(0xFFB27AAA),
        'accentPlate': Color(0xFF4F72C4),
        'accent2Plate': Color(0xFF9C5296),
        'tap': Color(0xFFA9C4EE),
        'error': Color(0xFFD08C9E),
        'success': Color(0xFF8FB0B4),
        'warning': Color(0xFFC3B6CE),
      },
    );
  });
}

void _stepTests() {
  test('spacing has seven named steps', () {
    final s = OsmlTokens.dark.space;

    expect(
      [s.xxs, s.xs, s.sm, s.md, s.lg, s.xl, s.xxl],
      [2, 4, 8, 12, 18, 24, 36],
    );
  });

  test('type has six named steps with their size and weight', () {
    final t = OsmlTokens.dark.type;
    final steps = [t.label, t.detail, t.body, t.title, t.heading, t.display];

    expect(
      [for (final step in steps) step.fontSize],
      [11, 12.66, 14.24, 15.82, 20, 30],
    );
    expect(
      [for (final step in steps) step.fontWeight],
      [
        FontWeight.w700,
        FontWeight.w400,
        FontWeight.w400,
        FontWeight.w700,
        FontWeight.w700,
        FontWeight.w700,
      ],
    );
    expect([for (final step in steps) step.height], everyElement(1.3));
    expect([for (final step in steps) step.color], everyElement(isNull));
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
    expect(OsmlTokens.dark.space.md, isPositive);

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
