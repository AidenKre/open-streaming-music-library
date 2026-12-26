import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/main.dart';
import 'package:frontend/ui/design/tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  _registryTests();
  _ownerTests();
}

Future<Map<String, String>> _registeredLicences() async {
  addTearDown(LicenseRegistry.reset);
  addFontLicences();
  return {
    await for (final entry in LicenseRegistry.licenses)
      entry.packages.join(', '): entry.paragraphs
          .map((paragraph) => paragraph.text)
          .join('\n'),
  };
}

void _registryTests() {
  test('the licence registry holds the licence of each typeface', () async {
    final licences = await _registeredLicences();

    expect(
      licences.keys,
      unorderedEquals([
        for (final typeface in OsmlTypeface.values) typeface.family,
      ]),
    );
    const terms = 'SIL OPEN FONT LICENSE Version 1.1';
    expect(licences, {
      'Atkinson Hyperlegible Mono': allOf(
        contains('The Atkinson Hyperlegible Mono Project Authors'),
        contains(terms),
      ),
      'IBM Plex Mono': allOf(contains('IBM Corp.'), contains(terms)),
    });
  });
}

void _ownerTests() {
  test('each licence names the owner that its font file names', () async {
    final licences = await _registeredLicences();

    for (final typeface in OsmlTypeface.values) {
      final (font, owner) = switch (typeface) {
        .text => (
          'assets/fonts/AtkinsonHyperlegibleMono-Variable.ttf',
          'The Atkinson Hyperlegible Mono Project Authors',
        ),
        .headline => ('assets/fonts/IBMPlexMono-Regular.ttf', 'IBM Corp.'),
      };
      // The names in a font file have two bytes a letter, the first one zero.
      final names = String.fromCharCodes(
        File(font).readAsBytesSync().where((byte) => byte != 0),
      );
      expect(names, contains(owner), reason: font);
      expect(licences[typeface.family], contains(owner), reason: font);
    }
  });
}
