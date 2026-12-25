// A library sync whose session ends while the server's answer is on its way.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/server_binding.dart';
import '../helpers/stamped_server.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

late AppDatabase _db;
late ProviderContainer _scope;

/// Completes when the server is asked for its changes.
late Completer<void> _asked;
late Completer<Map<String, Object?>> _page;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    _db = testDatabase();
    await seedTestBinding(_db, baseUrl: 'http://s', instanceId: boundInstance);
    final controlled = ControlledGate(_db);
    addTearDown(controlled.dispose);
    _asked = Completer();
    _page = Completer();
    final server = StampedServer()
      ..onChanges = (_) {
        _asked.complete();
        return _page.future;
      };
    _scope = testContainer(
      db: _db,
      api: server.client,
      gate: controlled.gate,
      offline: false,
      disposeAtEnd: false,
    );
    await _scope.read(trackSyncProvider.future);
    await verifyGate(controlled, url: 'http://s', instanceId: boundInstance);
  });

  _signedOutTests();
}

void _signedOutTests() {
  test('a sign-out while a page is on its way ends the sync without an error, '
      'and nothing of the page is written', () async {
    await seedTrackRow(_db, 'u1');
    final before = await catalogAndOutboxSnapshot(_db);
    final sync = _scope.read(trackSyncProvider.notifier).sync();
    await _asked.future;

    await ServerBindingRepository(_db).fence();
    _scope.dispose();
    _page.complete({
      'changes': [
        {
          'type': 'upsert',
          'revision': 9,
          'uuid_id': 'u1',
          'track': trackJson('u1'),
        },
      ],
      'latestRevision': 9,
      'nextCursor': null,
    });

    await expectLater(sync, completes);
    expect(await catalogAndOutboxSnapshot(_db), before);
  });

  test('a sync that ends well after its session is gone ends without an '
      'error', () async {
    final sync = _scope.read(trackSyncProvider.notifier).sync();
    await _asked.future;

    _scope.dispose();
    _page.complete({
      'changes': <Object>[],
      'latestRevision': 0,
      'nextCursor': null,
    });

    await expectLater(sync, completes);
  });

  test('a sync that waits for the running one does not start once its session '
      'is gone', () async {
    final notifier = _scope.read(trackSyncProvider.notifier);
    final running = notifier.sync();
    await _asked.future;
    final waiting = notifier.syncFresh();

    _scope.dispose();
    _page.complete({
      'changes': <Object>[],
      'latestRevision': 0,
      'nextCursor': null,
    });

    await expectLater(running, completes);
    expect(await waiting, isFalse);
  });
}
