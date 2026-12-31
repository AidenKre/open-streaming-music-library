// A user's own press for a fresh sync: how long it waits and how it ends.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:frontend/services/library_refresh.dart';
import 'package:frontend/services/library_sync_request.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/queued_toasts.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

/// A server with nothing new, whose first answer can be held back.
class _Server {
  final firstAsked = Completer<void>();
  final _release = Completer<void>();
  int pulls = 0;

  void release() => _release.complete();

  Future<http.Response> answer(http.Request request) async {
    pulls++;
    if (pulls == 1) {
      firstAsked.complete();
      await _release.future;
    }
    return http.Response(
      jsonEncode({
        'changes': <dynamic>[],
        'latestRevision': 0,
        'nextCursor': null,
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

/// An outbox whose work after a good sync throws.
class _ThrowingOutbox extends EditOutbox {
  _ThrowingOutbox(Ref ref, AppDatabase db, TracksApi api)
    : super(db: db, api: api, mutex: ref.read(editSyncMutexProvider), ref: ref);

  @override
  Future<void> retryTakeServerResolutions() async =>
      throw StateError('no database');
}

typedef _Rig = ({ProviderContainer c, _Server server, ControlledGate gate});

Future<_Rig> _rig({bool throwsAfterSync = false}) async {
  SharedPreferences.setMockInitialValues({});
  final db = testDatabase();
  await seedTestBinding(db, baseUrl: 'http://s');
  final gate = ControlledGate(db);
  addTearDown(gate.dispose);
  final server = _Server();
  final api = testApiClient('http://s', MockClient(server.answer));
  final tracksApi = TracksApi(api: api);
  final c = testContainer(
    db: db,
    api: api,
    gate: gate.gate,
    offline: false,
    overrides: [
      tracksApiProvider.overrideWithValue(tracksApi),
      if (throwsAfterSync)
        editOutboxProvider.overrideWith(
          (ref) => _ThrowingOutbox(ref, db, tracksApi),
        ),
    ],
  );
  await c.read(trackSyncProvider.future);
  await verifyGate(gate, url: 'http://s', instanceId: testInstanceId);
  await gate.gate.awaitVerified();
  return (c: c, server: server, gate: gate);
}

/// Starts a new check of the connection, whose answer the caller gives.
Future<(ProbeTicket, Future<void>)> _checkAgain(ControlledGate gate) async {
  final after = gate.probeSequence;
  final checked = gate.gate.startConnection('http://s');
  return (await gate.nextProbe(after: after, url: 'http://s'), checked);
}

void main() {
  _unverifiedTests();
  _manyPressTests();
  _errorTests();
}

void _unverifiedTests() {
  test('a press that waits for the running sync ends without one when the '
      'connection is found unverified', () async {
    final (:c, :server, :gate) = await _rig();
    final sync = c.read(trackSyncProvider.notifier);
    final running = sync.sync();
    await server.firstAsked.future;
    var isEnded = false;
    final press = sync.syncFreshForUserAction().whenComplete(
      () => isEnded = true,
    );
    await pumpEventQueue();

    final (probe, checked) = await _checkAgain(gate);
    probe.fail(Exception('the proxy asks to sign in'));
    await checked;
    server.release();
    await running;
    await pumpEventQueue();

    expect(isEnded, isTrue);
    expect(await press, isNull);
    expect(server.pulls, 1);
  });
}

void _manyPressTests() {
  test('seven presses that wait for one sync each get a good sync, also when '
      'the connection is being checked as it ends', () async {
    final (:c, :server, :gate) = await _rig();
    final sync = c.read(trackSyncProvider.notifier);
    final running = sync.sync();
    await server.firstAsked.future;
    final presses = [for (var i = 0; i < 7; i++) sync.syncFreshForUserAction()];
    await pumpEventQueue();

    final (probe, checked) = await _checkAgain(gate);
    server.release();
    await running;
    await pumpEventQueue();
    probe.respond(testInstanceId);
    await checked;

    expect(await Future.wait(presses), List.filled(7, const NoSyncLine()));
    expect(server.pulls, 8);
  });
}

void _errorTests() {
  test('when the work after a good sync throws, Refresh and Sync now both say '
      'that the sync failed', () async {
    final (:c, :server, gate: _) = await _rig(throwsAfterSync: true);
    server.release();
    final ends = <SyncLine?>[];
    final refresh = Provider(
      (ref) => LibraryRefresh(() => ref, onEnd: ends.add),
    );
    c.listen(refresh, (_, _) {});

    await c.read(refresh).press();
    expect(queuedToasts(c).map((toast) => toast.message), [
      SyncFailedLine.sentence,
    ]);
    expect(ends, [null]);

    c.listen(librarySyncRequestProvider, (_, _) {});
    await c.read(librarySyncRequestProvider.notifier).syncNow();
    expect(c.read(librarySyncRequestProvider), const SyncFailedLine());
  });
}
