import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';

import '../helpers/test_database.dart';
import '../repositories/catalog_seed.dart';

late AppDatabase _db;

void main() {
  setUp(() => _db = testDatabase());

  _accentTests();
  _orderTests();
  _signTests();
}

/// An artist and an album of each of [names].
Future<void> _seedNames(List<String> names) async {
  final seed = CatalogSeed(_db);
  for (final (i, name) in names.indexed) {
    await seed.artist(i + 1, name);
    await seed.album(i + 1, artistId: i + 1, name: name);
  }
}

/// What [typed] suggests for an artist and for an album: the same here.
Future<void> _expectSuggested(String typed, List<String> names) async {
  expect(await _db.artistSuggestions(typed), names, reason: 'artist "$typed"');
  expect(await _db.albumSuggestions(typed), names, reason: 'album "$typed"');
}

void _accentTests() {
  test('a name is suggested whatever the accents and capital letters of what '
      'is typed', () async {
    await _seedNames(['Édith Piaf', 'Кино', 'Zebra', 'The Eagles']);
    for (final typed in ['É', 'é', 'e', 'e\u0301', ' édith p', 'EDITH']) {
      await _expectSuggested(typed, ['Édith Piaf']);
    }
    await _expectSuggested('кино', ['Кино']);
    await _expectSuggested('К', ['Кино']);
    // A leading "The" is typed like any other word.
    await _expectSuggested('thé e', ['The Eagles']);
    // An accent without a letter asks for nothing.
    await _expectSuggested('\u0301', []);
  });
}

void _orderTests() {
  test('the first eight names from A to Z are suggested, one with an accent in '
      'its place', () async {
    await _seedNames([for (final end in 'hgfedcba'.split('')) 'E$end', 'Éa']);
    await _expectSuggested('e', [
      ...['Ea', 'Éa', 'Eb', 'Ec', 'Ed', 'Ee', 'Ef', 'Eg'],
    ]);
  });
}

void _signTests() {
  test(r'a typed %, _ or \ suggests only names that begin with that '
      'sign', () async {
    await _seedNames(['%Énorme', '_Été', r'\Âge', 'Énorme', '100% Été']);
    for (final (typed, name) in [
      ('%', '%Énorme'),
      ('%e', '%Énorme'),
      ('_', '_Été'),
      ('_e', '_Été'),
      (r'\a', r'\Âge'),
    ]) {
      await _expectSuggested(typed, [name]);
    }
  });
}
