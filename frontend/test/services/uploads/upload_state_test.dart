// The state the Uploads page observes (views observe model state). The
// scope's upload intents as a stream for the current binding (rows of an
// earlier sign-in are not shown as pending work), and a file held back by a
// busy server reads as "waiting for the server", never as an error.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_review.dart';

import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

Future<void> _insert(
  AppDatabase db,
  String item,
  String state, {
  required String token,
  String? error,
  String batch = 'b',
  int selectionIndex = 0,
  int createdAt = 1,
}) => db
    .into(db.uploadIntents)
    .insert(
      UploadIntentsCompanion.insert(
        itemUuid: item,
        batchUuid: batch,
        selectionIndex: selectionIndex,
        displayName: '$item.flac',
        lastState: state,
        lastErrorCode: Value(error),
        localBindingId: token,
        createdAt: createdAt,
        updatedAt: 1,
      ),
    );

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late String token;

  setUp(() async {
    db = testDatabase();
    token = await seedTestBinding(db, reconciled: true);
    c = testContainer(db: db);
  });

  testWidgets('the intents of one batch of this binding, following '
      'writes', (tester) async {
    // `a` was created before `b` but has the later selection index: the
    // order is by creation first. `old` is of an earlier sign-in and
    // `other` of another batch: neither is shown.
    await _insert(
      db,
      'a',
      'allocated',
      token: token,
      selectionIndex: 5,
      createdAt: 1,
    );
    await _insert(db, 'old', 'allocated', token: 'earlier-token');
    await _insert(db, 'other', 'allocated', token: token, batch: 'other');
    // One listener; its data and errors are buffered, so no emission is
    // skipped and none is waited for by turns of the event loop.
    final emissions = StreamController<List<String>>();
    final sub = c
        .read(uploadReviewIntentsProvider)(['b'])
        .listen(
          (rows) => emissions.add([for (final i in rows) i.itemUuid]),
          onError: emissions.addError,
        );
    addTearDown(emissions.close);
    final seen = StreamIterator(emissions.stream);
    addTearDown(seen.cancel);

    var next = seen.moveNext();
    expect(await next, isTrue);
    expect(seen.current, ['a']);

    next = seen.moveNext(); // armed before the write
    await _insert(
      db,
      'b',
      'allocating',
      token: token,
      selectionIndex: 0,
      createdAt: 2,
    );
    await tester.pump(UploadIntentStore.countGap);
    expect(await next, isTrue);
    expect(seen.current, ['a', 'b']);
    // Ends the wait of the list for further writes.
    unawaited(sub.cancel());
    await tester.pump();
  });

  test(
    'a busy server reads as waiting for the server, not as an error',
    () async {
      await _insert(
        db,
        'busy',
        'allocated',
        token: token,
        error: 'upload_slots_busy',
      );
      await _insert(
        db,
        'full',
        'allocated',
        token: token,
        error: 'insufficient_storage',
      );
      await _insert(db, 'plain', 'allocated', token: token);
      final store = c.read(uploadIntentStoreProvider);
      final byItem = {
        for (final i in await store.forBinding(token)) i.itemUuid: i,
      };
      expect(byItem['busy']!.waitingForServer, isTrue);
      expect(byItem['full']!.waitingForServer, isFalse);
      expect(byItem['plain']!.waitingForServer, isFalse);
    },
  );
}
