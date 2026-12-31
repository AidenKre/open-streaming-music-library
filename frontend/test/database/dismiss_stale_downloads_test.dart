import 'package:flutter_test/flutter_test.dart';

import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';

void main() {
  _longListTests();
}

void _longListTests() {
  test('the changed downloads among 40,000 ids are all dismissed, and no other '
      'one', () async {
    final db = testDatabase(interceptor: VariableLimit());
    await db.customStatement(
      'INSERT INTO tracks (uuid_id, created_at, last_updated, revision, '
      "file_path, downloaded_at_revision) VALUES ('u1', 0, 0, 9, '/1', 5), "
      "('u2', 0, 0, 7, '/2', 5), ('u3', 0, 0, 8, '/3', 5)",
    );

    await db.dismissStaleDownloads([
      'u2',
      for (var i = 0; i < 39998; i++) 'gone-$i',
      'u1',
    ]);

    expect(
      {
        for (final track in await db.select(db.tracks).get())
          track.uuidId: track.staleDismissedAtRevision,
      },
      {'u1': 9, 'u2': 7, 'u3': null},
    );
  });
}
