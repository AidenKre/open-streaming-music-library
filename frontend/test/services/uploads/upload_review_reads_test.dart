import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/query_probes.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';

bool _readsFiles(String sql) =>
    sql.startsWith('SELECT') &&
    sql.contains('"upload_intents"') &&
    sql.contains('ORDER BY');

void _throttleTests() {
  testWidgets('50 writes within half a second make the review read its files '
      'at most twice, and it ends with the last write', (tester) async {
    final reads = RowCounter(where: _readsFiles)..counting = true;
    final db = testDatabase(interceptor: reads);
    final store = UploadIntentStore(
      db: db,
      binding: ServerBindingRepository(db),
      clock: FakeClock(startUtcMs: 5000),
    );
    final token = await seedTestBinding(db, reconciled: true);
    await store.insertAll(token, [
      for (final batch in ['reviewed', 'sending'])
        NewUploadIntent(
          itemUuid: batch,
          batchUuid: batch,
          selectionIndex: 0,
          displayName: batch,
          descriptor: const UploadSourceDescriptor(
            path: '/a',
            length: 3,
            sha256: 'aa',
            mtimeMs: null,
          ),
        ),
    ], state: .allocated);

    for (final batches in [
      ['reviewed'],
      [for (var i = 0; i < 501; i++) 'other-$i', 'reviewed'],
    ]) {
      reads.reset();
      final seen = <String?>[];
      final sub = store
          .watchBatches(token, batches)
          .listen((rows) => seen.add(rows.single.lastErrorCode));
      await tester.pump();
      for (var write = 1; write <= 50; write++) {
        await store.update(token, [
          write.isEven ? 'reviewed' : 'sending',
        ], lastErrorCode: Value('write-$write'));
        await tester.pump(const Duration(milliseconds: 9));
      }
      await tester.pump(const Duration(milliseconds: 500));

      expect(reads.statements.length, lessThanOrEqualTo(2));
      expect(seen.last, 'write-50');
      unawaited(sub.cancel());
      await tester.pump();
    }
  });
}

void main() {
  _throttleTests();
}
