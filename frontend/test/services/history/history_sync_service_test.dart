// One history pass = upload, then pull.
//
//  * offline / unverified / no server support: no /history request; the
//    right backoff reason (capability-missing is "waiting for server history
//    support", not offline).
//  * upload: up to maxBatchesPerPass batches; ACK applied; a 409 quarantines
//    exactly the conflicting events and the healthy ones continue; a 413/422
//    quarantines the rejected batch (retained, not retried in a loop); a
//    malformed ACK clears nothing; a server/network error stops uploading
//    but the pull still runs.
//  * pull: pages from the history cursor up to maxPagesPerPass (budget ->
//    more work); a payload conflict blocks with the server events kept for
//    "Keep server version"; a regressed server is flagged; malformed pages
//    are transient failures.
//  * a fenced write (reset) ends the pass quietly.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/history/history_sync_service.dart';

import '../../helpers/fake_history_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';

HistoryEventPayload _event(String uuid, {double seconds = 30.5}) =>
    HistoryEventPayload(
      eventUuid: uuid,
      kind: 'play',
      entityType: 'track',
      entityRef: 't-1',
      occurredAt: 1000,
      secondsPlayed: seconds,
    );

HistoryServerEvent _server(
  String uuid,
  int revision, {
  double seconds = 30.5,
}) => HistoryServerEvent(
  payload: _event(uuid, seconds: seconds),
  revision: revision,
  receivedAt: 9,
);

ApiException _http(int status, Map<String, Object?> detail) =>
    ApiException(status, jsonEncode({'detail': detail}));

void main() {
  late AppDatabase db;
  late String token;
  late HistoryRepository repo;
  late FakeHistoryApi api;
  late SyncCursorStore cursors;
  var offline = false;
  var verified = true;
  var supported = true;

  setUp(() async {
    db = testDatabase();
    token = await seedTestBinding(db);
    repo = HistoryRepository(db);
    api = FakeHistoryApi(
      onPost: (batch) async => batch.eventUuids,
      onChanges: (_, _) async =>
          const HistoryPage(events: [], nextCursor: null, latestRevision: 0),
    );
    cursors = SyncCursorStore(db);
    offline = false;
    verified = true;
    supported = true;
  });

  HistorySyncService service({
    int batches = 10,
    int pages = 10,
    int pageSize = 200,
  }) => HistorySyncService(
    repository: repo,
    api: api,
    cursors: cursors,
    verifiedToken: () => verified ? token : null,
    isOffline: () => offline,
    supportsHistory: () async => supported,
    maxBatchesPerPass: batches,
    maxPagesPerPass: pages,
    pageSize: pageSize,
  );

  Future<Map<String, int>> pending() async => {
    for (final r
        in await db
            .customSelect(
              'SELECT event_uuid, pending_upload FROM history_events',
            )
            .get())
      r.read<String>('event_uuid'): r.read<int>('pending_upload'),
  };

  Future<Map<String, String>> failures() async => {
    for (final r
        in await db
            .customSelect(
              'SELECT event_uuid, reason FROM history_sync_failures',
            )
            .get())
      r.read<String>('event_uuid'): r.read<String>('reason'),
  };

  group('preconditions', () {
    test('offline: no request, offline wait', () async {
      offline = true;
      await repo.insertLocal(token, _event('a'));
      final out = await service().runPass({'timer'});
      expect(
        out,
        isA<PassFailed>().having(
          (f) => f.reason,
          'reason',
          BackoffReason.offline,
        ),
      );
      expect(api.postedUuids, isEmpty);
      expect(api.changeRequests, isEmpty);
    });

    test(
      'an unverified connection: no request, and the pass does not block',
      () async {
        verified = false;
        final out = await service().runPass({'timer'});
        expect(out, isA<PassFailed>());
        expect(api.postedUuids, isEmpty);
        expect(api.changeRequests, isEmpty);
      },
    );

    test(
      'no server support: capability wait, capture kept, status says so',
      () async {
        supported = false;
        await repo.insertLocal(token, _event('a'));
        final s = service();
        final out = await s.runPass({'coldStart'});
        expect(
          out,
          isA<PassFailed>().having(
            (f) => f.reason,
            'reason',
            BackoffReason.capabilityMissing,
          ),
        );
        expect(api.postedUuids, isEmpty);
        expect(api.changeRequests, isEmpty);
        expect(s.status.value.waitingForServerSupport, isTrue);
        expect(await pending(), {'a': 1});
        supported = true;
        expect(await s.runPass({'appInfo'}), isA<PassDone>());
        expect(s.status.value.waitingForServerSupport, isFalse);
        expect(await pending(), {
          'a': 0,
        }, reason: 'the backlog uploads once supported');
      },
    );
  });

  group('branch audit (5A)', () {
    test('M1: a blocked pull keeps the upload\'s outcome (transient failure, '
        'more work)', () async {
      api.onChanges = (_, _) async => HistoryPage(
        events: [_server('srv', 5, seconds: 99)],
        nextCursor: null,
        latestRevision: 5,
      );
      await repo.insertLocal(
        token,
        _event('srv', seconds: 30.5),
      ); // the conflict
      await repo.insertLocal(token, _event('other'));
      api.onPost = (_) async =>
          throw _http(503, {'code': 'history_unavailable', 'message': 'busy'});
      final s = service();
      final out = await s.runPass({'poll'});
      expect(s.status.value.blockedConflicts, isNotEmpty);
      expect(
        out,
        isA<PassFailed>().having(
          (f) => f.reason,
          'reason',
          BackoffReason.transient,
        ),
        reason: 'the failed upload still backs off and retries',
      );
    });

    test(
      'M1: a blocked pull with uploads left to do asks for more work',
      () async {
        api.onChanges = (_, _) async => HistoryPage(
          events: [_server('srv', 5, seconds: 99)],
          nextCursor: null,
          latestRevision: 5,
        );
        await repo.insertLocal(token, _event('srv', seconds: 30.5));
        for (var i = 0; i < 250; i++) {
          await repo.insertLocal(token, _event('bulk-$i'));
        }
        api.onPost = (batch) async => batch.eventUuids;
        final out = await service(batches: 1).runPass({'poll'});
        expect(out, isA<PassMoreWork>());
      },
    );

    test('M3: an unexpected error reaches diagnostics and backs off', () async {
      await repo.insertLocal(token, _event('a'));
      api.onPost = (_) async => throw StateError('disk I/O error');
      final s = service();
      final out = await s.runPass({'poll'});
      expect(
        out,
        isA<PassFailed>().having(
          (f) => f.reason,
          'reason',
          BackoffReason.transient,
        ),
      );
      expect(s.status.value.lastError, contains('disk I/O error'));
    });
  });

  group('live gate: a server that loses the capability (5-T11)', () {
    test(
      'a pull 404 means the capability is missing, not a transient error',
      () async {
        api.onChanges = (_, _) async =>
            throw _http(404, {'code': 'not_found', 'message': 'Not Found'});
        final s = service();
        final out = await s.runPass({'timer'});
        expect(
          out,
          isA<PassFailed>().having(
            (f) => f.reason,
            'reason',
            BackoffReason.capabilityMissing,
          ),
        );
        expect(s.status.value.waitingForServerSupport, isTrue);
      },
    );

    test('while waiting for support, a pass rechecks capabilities before any '
        'history request', () async {
      var refreshes = 0;
      var serverSupports = false; // what a fresh /app/info would say
      final s = HistorySyncService(
        repository: repo,
        api: api,
        cursors: cursors,
        verifiedToken: () => token,
        isOffline: () => false,
        supportsHistory: () async => supported,
        refreshCapabilities: () async {
          refreshes++;
          supported = serverSupports;
        },
      );
      api.onChanges = (_, _) async =>
          throw _http(404, {'code': 'not_found', 'message': 'Not Found'});
      await repo.insertLocal(token, _event('a'));
      api.onPost = (_) async =>
          throw _http(404, {'code': 'not_found', 'message': 'Not Found'});
      await s.runPass({
        'timer',
      }); // the cached capability still said yes: one 404
      final calls = api.postedUuids.length + api.changeRequests.length;
      expect(await s.runPass({'localInsert'}), isA<PassFailed>());
      expect(await s.runPass({'timer'}), isA<PassFailed>());
      expect(
        refreshes,
        2,
        reason: 'each pass while waiting rechecks /app/info',
      );
      expect(
        api.postedUuids.length + api.changeRequests.length,
        calls,
        reason: 'no history request while the server lacks support',
      );
      serverSupports = true; // the server gained support
      api.onPost = (batch) async => batch.eventUuids;
      api.onChanges = (_, _) async =>
          const HistoryPage(events: [], nextCursor: null, latestRevision: 0);
      expect(await s.runPass({'appResume'}), isA<PassDone>());
      expect(s.status.value.waitingForServerSupport, isFalse);
      expect(await pending(), {
        'a': 0,
      }, reason: 'the backlog uploads once supported');
    });
  });

  // An unknown capability (app info not loaded) is a short transient wait,
  // never "the server lacks history".
  test(
    'an unknown capability is transient, not "waiting for support"',
    () async {
      final s = HistorySyncService(
        repository: repo,
        api: api,
        cursors: cursors,
        verifiedToken: () => token,
        isOffline: () => false,
        supportsHistory: () async => null,
      );
      final out = await s.runPass({'coldStart'});
      expect(
        out,
        isA<PassFailed>().having(
          (f) => f.reason,
          'reason',
          BackoffReason.transient,
        ),
      );
      expect(s.status.value.waitingForServerSupport, isFalse);
      expect(api.postedUuids, isEmpty);
    },
  );

  for (final loseVerification in [true, false]) {
    test(
      'connection changes during capability load: gate=$loseVerification',
      () async {
        await repo.insertLocal(token, _event('waiting'));
        final entered = Completer<void>();
        final capability = Completer<bool?>();
        final s = HistorySyncService(
          repository: repo,
          api: api,
          cursors: cursors,
          verifiedToken: () => verified ? token : null,
          isOffline: () => offline,
          supportsHistory: () {
            entered.complete();
            return capability.future;
          },
        );
        final pass = s.runPass({'coldStart'});
        await entered.future;
        if (loseVerification) {
          verified = false;
        } else {
          offline = true;
        }
        capability.complete(true);
        expect(
          await pass,
          isA<PassFailed>().having(
            (f) => f.reason,
            'reason',
            BackoffReason.offline,
          ),
        );
        expect(api.postedUuids, isEmpty);
        expect(api.changeRequests, isEmpty);
        expect(await pending(), {'waiting': 1});
      },
    );
  }

  test(
    'losing verification after an upload prevents subsequent requests',
    () async {
      await repo.insertLocal(token, _event('a'));
      api.onPost = (batch) async {
        verified = false;
        return batch.eventUuids;
      };
      final out = await service().runPass({'poll'});
      expect(
        out,
        isA<PassFailed>().having(
          (f) => f.reason,
          'reason',
          BackoffReason.offline,
        ),
      );
      expect(api.postedUuids, [
        ['a'],
      ]);
      expect(api.changeRequests, isEmpty);
    },
  );

  group('upload', () {
    test('a partial ACK stops upload for this pass but still pulls', () async {
      await repo.insertLocal(token, _event('a'));
      await repo.insertLocal(token, _event('b'));
      api.onPost = (_) async => ['a'];
      final out = await service().runPass({'poll'});
      expect(
        out,
        isA<PassFailed>().having(
          (f) => f.reason,
          'reason',
          BackoffReason.transient,
        ),
      );
      expect(api.postedUuids, [
        ['a', 'b'],
      ], reason: 'no immediate resend loop');
      expect(api.changeRequests.map((r) => r.after).toList(), [0]);
      expect(await pending(), {'a': 0, 'b': 1});
    });
    test('uploads pending batches, applies the ACK, then pulls', () async {
      for (final id in ['a', 'b', 'c']) {
        await repo.insertLocal(token, _event(id));
      }
      final out = await service().runPass({'localInsert'});
      expect(out, isA<PassDone>());
      expect(api.postedUuids, [
        ['a', 'b', 'c'],
      ]);
      expect(await pending(), {'a': 0, 'b': 0, 'c': 0});
      expect(api.changeRequests.map((r) => r.after).toList(), [0]);
    });

    test(
      'a 409 quarantines exactly the conflicting events; others continue',
      () async {
        for (final id in ['a', 'bad', 'c']) {
          await repo.insertLocal(token, _event(id));
        }
        api.onPost = (batch) async {
          if (batch.eventUuids.contains('bad')) {
            throw _http(409, {
              'error': 'history_event_conflict',
              'message': 'conflict',
              'retryable': false,
              'conflicting_event_uuids': ['bad'],
            });
          }
          return batch.eventUuids;
        };
        final s = service();
        await s.runPass({'timer'});
        expect(await failures(), {'bad': 'conflict'});
        expect(await pending(), {
          'a': 0,
          'bad': 1,
          'c': 0,
        }, reason: 'retained, never regenerated');
        expect(api.postedUuids.last, ['a', 'c']);
        expect(s.status.value.lastError, isNotNull);
      },
    );

    for (final status in [413, 422]) {
      test(
        'a $status rejection quarantines the batch (retained, no loop)',
        () async {
          await repo.insertLocal(token, _event('a'));
          api.onPost = (_) async => throw _http(status, {
            'error': 'rejected',
            'message': 'no',
            'retryable': false,
          });
          await service().runPass({'timer'});
          expect(await failures(), {'a': 'rejected'});
          expect(await pending(), {'a': 1});
          expect(
            api.postedUuids,
            hasLength(1),
            reason: 'not resubmitted in the pass',
          );
        },
      );
    }

    // A body-size refusal (a proxy with a smaller limit) or an index-less 422
    // says nothing about which event is bad: the batch is halved until the
    // refused event stands alone, and only that event is quarantined.
    test(
      'a 413 halves the batch; only an event refused alone is held back',
      () async {
        for (final id in ['a', 'b', 'big', 'c', 'd']) {
          await repo.insertLocal(token, _event(id));
        }
        api.onPost = (batch) async {
          if (batch.eventUuids.length > 2 || batch.eventUuids.contains('big')) {
            throw _http(413, {
              'error': 'too_large',
              'message': 'no',
              'retryable': false,
            });
          }
          return batch.eventUuids;
        };
        final s = service();
        await s.runPass({'timer'});
        expect(await failures(), {'big': 'rejected'});
        expect(await pending(), {'a': 0, 'b': 0, 'big': 1, 'c': 0, 'd': 0});
        expect(api.postedUuids.first, ['a', 'b', 'big', 'c', 'd']);
        expect(
          api.postedUuids.where((p) => p.contains('big')).last,
          ['big'],
          reason: 'quarantined only once it was refused alone',
        );
      },
    );

    test('an index-less 422 halves the batch the same way', () async {
      for (final id in ['a', 'bad', 'c']) {
        await repo.insertLocal(token, _event(id));
      }
      api.onPost = (batch) async {
        if (batch.eventUuids.contains('bad')) {
          throw _http(422, {
            'error': 'rejected',
            'message': 'no',
            'retryable': false,
          });
        }
        return batch.eventUuids;
      };
      await service().runPass({'timer'});
      expect(await failures(), {'bad': 'rejected'});
      expect(await pending(), {'a': 0, 'bad': 1, 'c': 0});
    });

    test('the halved batch size carries to the next pass', () async {
      for (final id in ['a', 'b', 'c', 'd']) {
        await repo.insertLocal(token, _event(id));
      }
      api.onPost = (batch) async {
        if (batch.eventUuids.length > 1) {
          throw _http(413, {
            'error': 'too_large',
            'message': 'no',
            'retryable': false,
          });
        }
        return batch.eventUuids;
      };
      final s = service();
      await s.runPass({'timer'});
      expect(await failures(), isEmpty);
      expect(await pending(), {'a': 0, 'b': 0, 'c': 0, 'd': 0});
      await repo.insertLocal(token, _event('e'));
      await repo.insertLocal(token, _event('f'));
      final before = api.postedUuids.length;
      await s.runPass({'timer'});
      expect(
        api.postedUuids.sublist(before),
        [
          ['e'],
          ['f'],
        ],
        reason: 'no new 413 round trip for the same limit',
      );
    });

    // Only the events the server names are held back.
    test('a 422 quarantines only the indexed event', () async {
      for (final id in ['a', 'bad', 'c']) {
        await repo.insertLocal(token, _event(id));
      }
      var calls = 0;
      api.onPost = (batch) async {
        calls++;
        if (batch.eventUuids.contains('bad')) {
          throw ApiException(
            422,
            jsonEncode({
              'detail': [
                {
                  'type': 'x',
                  'loc': [
                    'body',
                    'events',
                    batch.eventUuids.indexOf('bad'),
                    'kind',
                  ],
                  'msg': 'bad',
                },
              ],
            }),
          );
        }
        return batch.eventUuids;
      };
      await service().runPass({'timer'});
      expect(await failures(), {'bad': 'rejected'});
      expect(await pending(), {'a': 0, 'bad': 1, 'c': 0});
      expect(calls, 2);
    });

    test(
      'a 409 that names none of the batch is a protocol error, not a loop',
      () async {
        await repo.insertLocal(token, _event('a'));
        api.onPost = (_) async => throw _http(409, {
          'error': 'history_event_conflict',
          'message': 'x',
          'retryable': false,
          'conflicting_event_uuids': ['not-in-batch'],
        });
        final out = await service().runPass({'timer'});
        expect(
          out,
          isA<PassFailed>().having(
            (f) => f.reason,
            'reason',
            BackoffReason.transient,
          ),
        );
        expect(api.postedUuids, hasLength(1));
        expect(await failures(), isEmpty);
      },
    );

    test('a 409 without a conflict list is a protocol error too', () async {
      await repo.insertLocal(token, _event('a'));
      api.onPost = (_) async => throw _http(409, {
        'error': 'history_event_conflict',
        'message': 'x',
        'retryable': false,
      });
      final out = await service().runPass({'timer'});
      expect(
        out,
        isA<PassFailed>().having(
          (f) => f.reason,
          'reason',
          BackoffReason.transient,
        ),
      );
      expect(await failures(), isEmpty);
    });

    test(
      'a malformed ACK clears nothing and the pass fails transiently',
      () async {
        await repo.insertLocal(token, _event('a'));
        api.onPost = (_) async => {'nope': 1};
        final out = await service().runPass({'timer'});
        expect(
          out,
          isA<PassFailed>().having(
            (f) => f.reason,
            'reason',
            BackoffReason.transient,
          ),
        );
        expect(await pending(), {'a': 1});
        expect(await failures(), isEmpty);
      },
    );

    test('a server error stops uploading but the pull still runs', () async {
      await repo.insertLocal(token, _event('a'));
      api.onPost = (_) async => throw ApiException(503, 'busy');
      api.onChanges = (_, _) async => HistoryPage(
        events: [_server('x', 4)],
        nextCursor: null,
        latestRevision: 4,
      );
      final out = await service().runPass({'timer'});
      expect(
        out,
        isA<PassFailed>().having(
          (f) => f.reason,
          'reason',
          BackoffReason.transient,
        ),
      );
      expect(await pending(), {'a': 1, 'x': 0});
      expect(await cursors.read(SyncStream.history), 4);
    });

    test('the batch budget yields with work left', () async {
      for (var i = 0; i < 5; i++) {
        await repo.insertLocal(token, _event('e$i'));
      }
      final s = HistorySyncService(
        repository: _SmallBatchRepository(db),
        api: api,
        cursors: cursors,
        verifiedToken: () => token,
        isOffline: () => false,
        supportsHistory: () async => true,
        maxBatchesPerPass: 2,
      );
      final out = await s.runPass({'timer'});
      expect(out, isA<PassMoreWork>());
      expect(api.postedUuids, [
        ['e0'],
        ['e1'],
      ]);
    });
  });

  group('pull', () {
    test('pages from the cursor until caught up', () async {
      api.onChanges = (after, _) async => switch (after) {
        0 => HistoryPage(
          events: [_server('x1', 3)],
          nextCursor: 3,
          latestRevision: 7,
        ),
        3 => HistoryPage(
          events: [_server('x2', 7)],
          nextCursor: null,
          latestRevision: 7,
        ),
        _ => throw StateError('unexpected after=$after'),
      };
      expect(await service().runPass({'poll'}), isA<PassDone>());
      expect(api.changeRequests.map((r) => r.after).toList(), [0, 3]);
      expect(await cursors.read(SyncStream.history), 7);
    });

    test('the page budget yields with work left', () async {
      var rev = 0;
      api.onChanges = (after, _) async {
        rev++;
        return HistoryPage(
          events: [_server('x$rev', after + 1)],
          nextCursor: after + 1,
          latestRevision: 99,
        );
      };
      final out = await service(pages: 3).runPass({'poll'});
      expect(out, isA<PassMoreWork>());
      expect(api.changeRequests.map((r) => r.after).toList(), [0, 1, 2]);
    });

    test(
      'a payload conflict blocks the pull with the server version kept',
      () async {
        await repo.insertLocal(token, _event('mine', seconds: 30.5));
        api.onPost = (_) async => <String>[]; // not acknowledged yet
        api.onChanges = (_, _) async => HistoryPage(
          events: [_server('mine', 5, seconds: 99)],
          nextCursor: null,
          latestRevision: 5,
        );
        final s = service();
        final out = await s.runPass({'poll'});
        // A diagnostic, not a 30-minute wait that would park uploads of
        // everything else. (The unacknowledged upload is not hidden by the
        // block: a short transient retry.)
        expect(
          out,
          isA<PassFailed>().having(
            (f) => f.reason,
            'reason',
            BackoffReason.transient,
          ),
        );
        expect(
          s.status.value.blockedConflicts.single.payload.secondsPlayed,
          99,
        );
        expect(await cursors.read(SyncStream.history), 0);
        // After "Keep server version" the next pass pages on and clears it.
        await repo.keepServerVersion(
          token,
          s.status.value.blockedConflicts.single,
        );
        expect(await s.runPass({'retry'}), isA<PassDone>());
        expect(s.status.value.blockedConflicts, isEmpty);
        expect(await cursors.read(SyncStream.history), 5);
      },
    );

    test('a regressed server is flagged', () async {
      await db.transaction(() => cursors.write(SyncStream.history, 50));
      api.onChanges = (_, _) async =>
          const HistoryPage(events: [], nextCursor: null, latestRevision: 10);
      final s = service();
      final out = await s.runPass({'poll'});
      expect(out, isA<PassDone>(), reason: 'a diagnostic; uploads continue');
      expect(s.status.value.serverRegressed, isTrue);
    });

    test('a malformed page is a transient failure', () async {
      api.onChanges = (_, _) async => throw const FormatException('bad page');
      final s = service();
      final out = await s.runPass({'poll'});
      expect(
        out,
        isA<PassFailed>().having(
          (f) => f.reason,
          'reason',
          BackoffReason.transient,
        ),
      );
      expect(s.status.value.lastError, contains('bad page'));
    });

    test('a later successful pass clears the last error', () async {
      api.onChanges = (_, _) async => throw const FormatException('bad page');
      final s = service();
      await s.runPass({'poll'});
      api.onChanges = (_, _) async =>
          const HistoryPage(events: [], nextCursor: null, latestRevision: 0);
      expect(await s.runPass({'poll'}), isA<PassDone>());
      expect(s.status.value.lastError, isNull);
    });

    test('a refusal the server calls final keeps its sentence for the '
        'statistics; a clean pass clears it', () async {
      const sentence =
          "The server doesn't have permission to read this music. "
          "The server's admin needs to fix it.";
      final s = service();

      // The pull refused.
      api.onChanges = (_, _) async => throw _http(503, {
        'error': 'library_folder_unusable',
        'message': sentence,
        'retryable': false,
      });
      await s.runPass({'poll'});
      expect(s.status.value.syncRefusal, sentence);
      expect(s.status.value.lastError, isNotNull);

      // An answer that does not call itself final carries no sentence.
      api.onChanges = (_, _) async => throw _http(503, {
        'error': 'busy',
        'message': 'Try later.',
        'retryable': true,
      });
      await s.runPass({'poll'});
      expect(s.status.value.syncRefusal, isNull);

      // The upload refused.
      await repo.insertLocal(token, _event('a'));
      api.onPost = (_) async => throw _http(503, {
        'error': 'library_folder_unusable',
        'message': sentence,
        'retryable': false,
      });
      api.onChanges = (_, _) async =>
          const HistoryPage(events: [], nextCursor: null, latestRevision: 0);
      await s.runPass({'timer'});
      expect(s.status.value.syncRefusal, sentence);

      // Any other failure replaces it with nothing.
      api.onPost = (_) async => throw const FormatException('bad page');
      await s.runPass({'timer'});
      expect(s.status.value.syncRefusal, isNull);

      api.onPost = (_) async => throw _http(503, {
        'error': 'library_folder_unusable',
        'message': sentence,
        'retryable': false,
      });
      await s.runPass({'timer'});
      expect(s.status.value.syncRefusal, sentence);

      // A clean pass clears it, as it clears lastError.
      api.onPost = (batch) async => batch.eventUuids;
      expect(await s.runPass({'timer'}), isA<PassDone>());
      expect(s.status.value.lastError, isNull);
      expect(s.status.value.syncRefusal, isNull);
    });
  });

  test('a fenced write (reset) ends the pass quietly', () async {
    await repo.insertLocal(token, _event('a'));
    api.onPost = (batch) async {
      return batch.eventUuids;
    };
    await ServerBindingRepository(db).fence();
    final out = await service().runPass({'timer'});
    expect(out, isA<PassDone>());
    expect(
      api.postedUuids,
      isEmpty,
      reason: 'the fenced batch read stops it first',
    );
  });

  // The connection can drop between the check and the send: the token is
  // withheld, which is "offline" for the runner and no error for the person.
  group('a withheld token', () {
    test(
      'on upload: fails the pass as offline and leaves lastError empty',
      () async {
        await repo.insertLocal(token, _event('a'));
        api.onPost = (_) async => throw const TokenWithheldException();
        final s = service();
        final out = await s.runPass({'timer'});
        expect(
          out,
          isA<PassFailed>().having(
            (f) => f.reason,
            'reason',
            BackoffReason.offline,
          ),
        );
        expect(s.status.value.lastError, isNull);
        expect(await pending(), {'a': 1});
        expect(api.changeRequests, isEmpty, reason: 'nothing more is sent');
      },
    );

    test(
      'on pull: fails the pass as offline and leaves lastError empty',
      () async {
        api.onChanges = (_, _) async => throw const TokenWithheldException();
        final s = service();
        final out = await s.runPass({'timer'});
        expect(
          out,
          isA<PassFailed>().having(
            (f) => f.reason,
            'reason',
            BackoffReason.offline,
          ),
        );
        expect(s.status.value.lastError, isNull);
        expect(await cursors.read(SyncStream.history), 0);
      },
    );
  });

  // A 401 parks the history runner (the session is signed out, the gate closed)
  // instead of a transient retry; nothing is quarantined or marked failed,
  // every event stays pending.
  group('a 401 parks', () {
    ApiException unauthorized() =>
        _http(401, {'code': 'invalid_token', 'message': 'Sign in again.'});

    test('on upload: parked, the events stay pending, no pull', () async {
      await repo.insertLocal(token, _event('a'));
      api.onPost = (_) async => throw unauthorized();
      final out = await service().runPass({'timer'});
      expect(out, isA<PassParked>());
      expect(await pending(), {'a': 1});
      expect(await failures(), isEmpty);
      expect(api.changeRequests, isEmpty, reason: 'no request after the 401');
    });

    test('on pull: parked, the cursor unchanged', () async {
      api.onChanges = (_, _) async => throw unauthorized();
      final out = await service().runPass({'timer'});
      expect(out, isA<PassParked>());
      expect(await cursors.read(SyncStream.history), 0);
    });
  });
}

/// One event per batch, to exercise the batch budget.
class _SmallBatchRepository extends HistoryRepository {
  _SmallBatchRepository(super.db);
  @override
  Future<HistoryUploadBatch?> nextUploadBatch(
    String bindingToken, {
    int maxEvents = HistoryRepository.maxBatchEvents,
    int maxBytes = HistoryRepository.maxBatchBytes,
  }) => super.nextUploadBatch(bindingToken, maxEvents: 1, maxBytes: maxBytes);
}
