// A server that was put back to an older copy does not know the start mark a
// device kept with the place it has read up to. Both change streams send that
// mark, and both take the answer for a restored server, whatever its newest
// revision is.
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/history_api.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/history_sync_service.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/server_binding.dart';
import '../helpers/stamped_server.dart' show trackJson;
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

/// Answers the questions for changes with [answers], in order, and keeps what
/// was asked.
class _Server {
  final answers = <Map<String, Object?>>[];
  final asked = <Map<String, String>>[];

  late final ApiClient client = testApiClient(
    'http://s',
    MockClient((request) async {
      asked.add(request.url.queryParameters);
      return http.Response(
        jsonEncode(answers.removeAt(0)),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );
}

Map<String, Object?> _track(String uuid, int revision) => {
  'type': 'upsert',
  'revision': revision,
  'uuid_id': uuid,
  'track': trackJson(uuid, revision: revision),
};

Map<String, Object?> _listen(String uuid, int revision) => {
  'event_uuid': uuid,
  'kind': 'play',
  'entity_type': 'track',
  'entity_ref': 't-1',
  'occurred_at': 1000,
  'seconds_played': 30.5,
  'track_length': null,
  'revision': revision,
  'received_at': 9,
};

/// An answer of the run [mark] to a question about [stream].
Map<String, Object?> _page(
  SyncStream stream,
  List<Map<String, Object?>> entries, {
  required int latest,
  required String? mark,
  int? next,
  bool isRestored = false,
}) => {
  switch (stream) {
    SyncStream.catalog => 'changes',
    SyncStream.history => 'events',
  }: entries,
  'nextCursor': next,
  'latestRevision': latest,
  'startMark': mark,
  'restored': isRestored,
};

void main() {
  _storeTests();
  _libraryTests();
  _historyTests();
  _listensOnlyTests();
  _lossTests();
}

void _storeTests() {
  test('a place and its mark are stored, replaced and rolled back '
      'together', () async {
    final db = testDatabase();
    final store = SyncCursorStore(db);
    expect(await store.place(SyncStream.catalog), (value: 0, startMark: null));

    await store.write(SyncStream.catalog, 42, startMark: 'run-1');
    await store.write(SyncStream.history, 7, startMark: 'run-2');
    await expectLater(
      db.transaction(() async {
        await store.write(SyncStream.catalog, 43, startMark: 'run-3');
        throw StateError('the page was not saved');
      }),
      throwsStateError,
    );
    expect(await store.place(SyncStream.catalog), (
      value: 42,
      startMark: 'run-1',
    ));

    // The mark of another run says nothing about this place.
    await store.write(SyncStream.catalog, 44);
    expect(await store.place(SyncStream.catalog), (value: 44, startMark: null));
    expect(await store.place(SyncStream.history), (
      value: 7,
      startMark: 'run-2',
    ));
  });
}

/// The library of a signed-in device.
Future<(ProviderContainer, AppDatabase)> _device(_Server server) async {
  SharedPreferences.setMockInitialValues({});
  final db = testDatabase();
  await seedTestBinding(db, baseUrl: 'http://s');
  final gate = ControlledGate(db);
  addTearDown(gate.dispose);
  final container = testContainer(
    db: db,
    api: server.client,
    gate: gate.gate,
    offline: false,
    overrides: [
      tracksApiProvider.overrideWithValue(TracksApi(api: server.client)),
      appInfoProvider.overrideWith(
        (ref) async => const AppInfo(
          features: FeatureBlocks(history: HistoryFeature(version: 1)),
        ),
      ),
    ],
  );
  await container.read(trackSyncProvider.future);
  await verifyGate(gate, url: 'http://s', instanceId: 'inst-1');
  await gate.gate.awaitVerified();
  return (container, db);
}

Future<List<String>> _tracks(AppDatabase db) async => [
  for (final track in await db.select(db.tracks).get()) track.uuidId,
];

void _libraryTests() {
  const stream = SyncStream.catalog;

  test('the library says at each sync that the server was restored, and '
      'keeps its tracks and its place', () async {
    final server = _Server();
    final (container, db) = await _device(server);
    final place = SyncCursorStore(db).place;
    Future<SyncLine> sync(Map<String, Object?> answer) async {
      server.answers.add(answer);
      await container.read(trackSyncProvider.notifier).sync();
      return container.read(trackSyncProvider).value!.library;
    }

    expect(
      await sync(
        _page(stream, [_track('a', 1300)], latest: 1300, mark: 'run-2'),
      ),
      const NoSyncLine(),
    );
    for (final latest in [1350, 1400]) {
      final end = await sync(
        _page(
          stream,
          [_track('b', latest)],
          latest: latest,
          mark: 'run-3',
          isRestored: true,
        ),
      );
      expect(end, const ServerRestoredLine());
      expect(await _tracks(db), ['a']);
      expect(await place(stream), (value: 1300, startMark: 'run-2'));
    }
    expect(server.asked.map((query) => query['start_mark']), [
      null,
      'run-2',
      'run-2',
    ]);
  });

  test('the first question sends no mark, and each page sends the mark of '
      'the page before it', () async {
    final server = _Server();
    final (container, db) = await _device(server);
    server.answers.addAll([
      _page(stream, [_track('a', 5)], latest: 9, mark: 'run-1', next: 5),
      _page(stream, [_track('b', 9)], latest: 9, mark: 'run-2'),
    ]);

    await container.read(trackSyncProvider.notifier).sync();

    expect(server.asked, [
      {'after_revision': '0', 'limit': '500'},
      {'after_revision': '5', 'limit': '500', 'start_mark': 'run-1'},
    ]);
    expect(await SyncCursorStore(db).place(stream), (
      value: 9,
      startMark: 'run-2',
    ));
  });

  test('a page that is not saved leaves the mark of the one before '
      'it', () async {
    final server = _Server();
    final (container, db) = await _device(server);
    await db.customStatement(
      "CREATE TRIGGER refused BEFORE INSERT ON tracks WHEN NEW.uuid_id = 'b' "
      "BEGIN SELECT RAISE(ABORT, 'refused'); END",
    );
    server.answers.addAll([
      _page(stream, [_track('a', 5)], latest: 9, mark: 'run-1', next: 5),
      _page(stream, [_track('b', 9)], latest: 9, mark: 'run-2'),
    ]);

    await container.read(trackSyncProvider.notifier).sync();

    expect(await _tracks(db), ['a']);
    expect(await SyncCursorStore(db).place(stream), (
      value: 5,
      startMark: 'run-1',
    ));
  });
}

void _historyTests() {
  const stream = SyncStream.history;

  test('the listening history says at each sync that the server was restored, '
      'and keeps its listens and its mark', () async {
    final server = _Server();
    final db = testDatabase();
    final token = await seedTestBinding(db);
    final cursors = SyncCursorStore(db);
    final service = HistorySyncService(
      repository: HistoryRepository(db),
      api: HistoryApi(api: server.client),
      cursors: cursors,
      verifiedToken: () => token,
      isOffline: () => false,
      supportsHistory: () async => true,
    );
    const first = '11111111-1111-4111-8111-111111111111';
    const second = '22222222-2222-4222-8222-222222222222';

    server.answers.add(
      _page(stream, [_listen(first, 1300)], latest: 1300, mark: 'run-2'),
    );
    expect(await service.runPass({'poll'}), isA<PassDone>());
    expect(service.status.value.serverRegressed, isFalse);

    for (final latest in [1350, 1400]) {
      // The first answer has the listen sent again.
      if (latest == 1400) {
        server.answers.add({
          'acknowledged': [first],
        });
      }
      server.answers.add(
        _page(
          stream,
          [_listen(second, latest)],
          latest: latest,
          mark: 'run-3',
          isRestored: true,
        ),
      );
      await service.runPass({'poll'});
      expect(service.status.value.serverRegressed, isTrue);
      final kept = await db.select(db.historyEvents).get();
      expect(kept.map((event) => event.eventUuid), [first]);
      expect(await cursors.place(stream), (value: 0, startMark: 'run-2'));
    }
    expect(server.asked, [
      {'after': '0', 'limit': '200'},
      {'after': '1300', 'limit': '200', 'start_mark': 'run-2'},
      isEmpty, // the listen, sent again
      {'after': '0', 'limit': '200', 'start_mark': 'run-2'},
    ]);
  });
}

void _listensOnlyTests() {
  const library = SyncStream.catalog;
  const history = SyncStream.history;

  test('answers without changes leave both marks as they were, so a restore '
      'that cost only listens is said of the listens alone', () async {
    final server = _Server();
    final (container, db) = await _device(server);
    final place = SyncCursorStore(db).place;
    Future<SyncLine> sync(
      Map<String, Object?> libraryAnswer,
      Map<String, Object?> historyAnswer,
    ) async {
      server.answers.addAll([libraryAnswer, historyAnswer]);
      await container.read(trackSyncProvider.notifier).sync();
      await container.read(historySyncServiceProvider).runPass({'poll'});
      return container.read(syncLineProvider);
    }

    const listen = '11111111-1111-4111-8111-111111111111';
    expect(
      await sync(
        _page(library, [_track('a', 5)], latest: 5, mark: 'run-1'),
        _page(history, [_listen(listen, 7)], latest: 7, mark: 'run-1'),
      ),
      const NoSyncLine(),
    );
    expect(
      await sync(
        _page(library, [], latest: 5, mark: 'run-2'),
        _page(history, [], latest: 7, mark: 'run-2'),
      ),
      const NoSyncLine(),
    );
    expect(await place(library), (value: 5, startMark: 'run-1'));
    expect(await place(history), (value: 7, startMark: 'run-1'));

    expect(
      await sync(
        _page(library, [], latest: 5, mark: 'run-3'),
        _page(history, [], latest: 6, mark: 'run-3', isRestored: true),
      ),
      const ListensRestoredLine(),
    );
    expect(await place(library), (value: 5, startMark: 'run-1'));
    expect(server.asked.map((query) => query['start_mark']), [
      null,
      null,
      for (var i = 0; i < 4; i++) 'run-1',
    ]);
  });
}

void _lossTests() {
  test('the question before the reset asks for the listens when only the '
      'library is known to be restored, and says when it got no '
      'answer', () async {
    const library = SyncStream.catalog;
    const history = SyncStream.history;
    const listen = '11111111-1111-4111-8111-111111111111';
    final server = _Server();
    final (container, db) = await _device(server);
    final reset = container.read(localResetServiceProvider);
    server.answers.addAll([
      _page(library, [_track('a', 5)], latest: 5, mark: 'run-2'),
      _page(history, [_listen(listen, 7)], latest: 7, mark: 'run-2'),
      _page(library, [], latest: 5, mark: 'run-3', isRestored: true),
    ]);
    await container.read(trackSyncProvider.notifier).sync();
    await container.read(historySyncServiceProvider).runPass({'poll'});
    await container.read(trackSyncProvider.notifier).sync();
    expect(container.read(syncLineProvider), const ServerRestoredLine());

    server.answers.add({'unreadable': true});
    expect(await reset.pendingLossSummaries(), [
      LocalResetService.uncountedLossSummary,
    ]);

    // What this device knows to be unsent is named beside what it cannot
    // count.
    const unsent = '22222222-2222-4222-8222-222222222222';
    final binding = await ServerBindingRepository(db).current();
    await container
        .read(historyRepositoryProvider)
        .insertLocal(
          binding!.localBindingId,
          HistoryEventPayload(
            eventUuid: unsent,
            kind: 'play',
            entityType: 'track',
            entityRef: 't-1',
            occurredAt: 1000,
          ),
        );
    server.answers.add({'unreadable': true});
    expect(await reset.pendingLossSummaries(), [
      '1 unsent history event',
      LocalResetService.uncountedLossSummary,
    ]);

    server.answers.add(
      _page(history, [], latest: 6, mark: 'run-3', isRestored: true),
    );
    for (var i = 0; i < 2; i++) {
      expect(await reset.pendingLossSummaries(), [
        '2 history events that the restored server may not have',
      ]);
    }
    expect(server.answers, isEmpty);
  });
}
