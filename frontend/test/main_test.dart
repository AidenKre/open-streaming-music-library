import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the licence registry holds the licence of each typeface', () async {
    addTearDown(LicenseRegistry.reset);

    addFontLicences();

    final licences = {
      await for (final entry in LicenseRegistry.licenses)
        entry.packages.join(', '): entry.paragraphs
            .map((paragraph) => paragraph.text)
            .join('\n'),
    };
    const terms = 'SIL OPEN FONT LICENSE Version 1.1';
    expect(licences, {
      'Atkinson Hyperlegible Mono': allOf(
        contains('Braille Institute of America, Inc.'),
        contains(terms),
      ),
      'IBM Plex Mono': allOf(contains('IBM Corp.'), contains(terms)),
    });
  });
}
