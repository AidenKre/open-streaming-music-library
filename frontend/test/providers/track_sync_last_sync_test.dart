import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_clock.dart';
import '../helpers/server_binding.dart';
import '../helpers/stamped_server.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

final _firstEnd = DateTime.utc(2026, 3, 4, 5, 6, 7);

late FakeClock _clock;
late AppDatabase _db;
late ControlledGate _controlled;
late StampedServer _server;
late ProviderContainer _scope;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    _clock = FakeClock(startUtcMs: _firstEnd.millisecondsSinceEpoch);
    _db = testDatabase();
    await seedTestBinding(_db, baseUrl: 'http://s', instanceId: boundInstance);
    _controlled = ControlledGate(_db);
    _server = StampedServer();
    _scope = testContainer(
      db: _db,
      api: _server.client,
      gate: _controlled.gate,
      offline: false,
      clock: _clock,
    );
    addTearDown(_controlled.dispose);
    await _scope.read(trackSyncProvider.future);
    await verifyGate(_controlled, url: 'http://s', instanceId: boundInstance);
  });

  _endTests();
  _stoppedTests();
}

TrackSyncNotifier get _sync => _scope.read(trackSyncProvider.notifier);

Future<DateTime?> _libraryEnd() async =>
    (await _scope.read(lastSyncsProvider.future)).endedAt[SyncJob.library];

/// One sync that ends well at [_firstEnd]; the clock then goes on.
Future<void> _syncOnceWell() async {
  await _sync.sync();
  expect(await _libraryEnd(), _firstEnd);
  _clock.advance(const Duration(hours: 1));
}

void _endTests() {
  test('every library sync that ends well has its time kept, and the refresh '
      'of a single track has not', () async {
    await seedTrackRow(_db, 'u1');
    _server.onGetTrack = (uuid) => (200, trackJson(uuid));
    await _syncOnceWell();

    expect(await _sync.refreshTracks({'u1'}), isTrue);
    expect(await _libraryEnd(), _firstEnd);

    await _sync.sync();
    expect(await _libraryEnd(), DateTime.utc(2026, 3, 4, 6, 6, 7));
  });

  final failures = <String, void Function()>{
    'fails': () =>
        // A cursor that does not advance.
        _server.onChanges = (_) => {
          'changes': <dynamic>[],
          'latestRevision': 0,
          'nextCursor': 0,
        },
    'is refused': () => _server
      ..changesStatus = 503
      ..onChanges = (_) => {
        'detail': {
          'error': 'library_folder_unusable',
          'message': 'The library folder cannot be used.',
          'retryable': false,
        },
      },
    'is answered as signed out': () => _server.changesStatus = 401,
    'is answered by another server': () => _server.stamp = otherInstance,
  };
  for (final MapEntry(key: what, value: answer) in failures.entries) {
    test('a library sync that $what leaves the earlier time', () async {
      await _syncOnceWell();
      answer();
      final asked = _server.requestsMatching('GET /changes').length;

      await _sync.sync();

      expect(_server.requestsMatching('GET /changes').length, asked + 1);
      expect(await _libraryEnd(), _firstEnd);
    });
  }
}

void _stoppedTests() {
  test('a library sync that stops before the changes are read, because the '
      'connection changed, leaves the earlier time', () async {
    await _syncOnceWell();
    for (final uuid in ['u1', 'u2']) {
      await seedTrackRow(_db, uuid);
      await _scope
          .read(editOutboxProvider)
          .enqueue(
            uuidId: uuid,
            edit: const MetadataEdit.empty().set('title', 'Mine'),
            writeMode: EditWriteMode.dbOnly,
            baseRevision: 5,
          );
    }
    _server.onPatchTrack = (uuid, _) {
      unawaited(_controlled.gate.startConnection('http://s'));
      return (200, {'uuid_id': uuid, 'revision': 6, 'master_written': false});
    };
    final asked = _server.requestsMatching('GET /changes').length;

    await _sync.sync();

    expect(_server.requestsMatching('PATCH'), hasLength(1));
    expect(_server.requestsMatching('GET /changes'), hasLength(asked));
    expect(await _libraryEnd(), _firstEnd);
  });
}
