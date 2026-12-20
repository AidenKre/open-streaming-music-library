import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('riverpod is a direct dependency', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final dependencies = pubspec
        .split(RegExp('^dependencies:', multiLine: true))
        .last
        .split(RegExp(r'^\S', multiLine: true))
        .first;

    expect(dependencies, matches(RegExp(r'^  riverpod: \S', multiLine: true)));
  });
}
