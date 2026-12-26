// The search over the connection the app opens itself.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';

import '../helpers/library_seed.dart';

void main() {
  test("the app's own connection to its file knows the function the search "
      'tables are written with', () async {
    final folder = Directory.systemTemp.createTempSync('osml-app-search-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final file = File('${folder.path}/database.db');
    final db = AppDatabase(AppDatabaseConnection(() async => file));
    addTearDown(db.close);

    await seedLibrary(db, [placedTrack('u1', (1, '椎名林檎'), (2, '三毒史'))]);

    final found = await db.getSearchResults('林檎');
    expect([for (final row in found.artists) row.read<int>('id')], [1]);
    final asked = await db
        .customSelect("SELECT indexed_text('毒史') AS t, indexed_text(NULL) AS n")
        .getSingle();
    expect(asked.data, {'t': '毒 史', 'n': null});
  });
}
