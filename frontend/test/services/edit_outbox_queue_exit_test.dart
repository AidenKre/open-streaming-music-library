// When an edit leaves the queue, when a kept one is sent again, and what
// stops the sending.
import 'dart:ui' show AppLifecycleState;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/history_sync_triggers.dart';
import 'package:frontend/services/library_sync_request.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/devices.dart';
import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/no_recovery.dart';
import '../helpers/test_database.dart';
import '../helpers/upload_manager_harness.dart' show ManualTimers;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  group('an answer that names no version', _unnamedAnswerTests);
  group('a batch kept with a sentence', _sendAgainTests);
  group('a connection that may not be used', _stopTests);
  group('a session that ends', _sessionEndTests);
}

Future<(EditServer, EditOutboxHarness)> _app() async {
  final server = EditServer();
  final h = await EditOutboxHarness.onServer(testDatabase(), server);
  return (server, h);
}

void _unnamedAnswerTests() {
  test('keeps the edit of a track, which the next flush sends again', () async {
    final (server, h) = await _app();
    server.patches.answerOnce((200, <String, Object?>{}));
    await h.editTrack('a', {'title': 'Mine'});

    await h.outbox.flush();
    expect((await h.entries()).single.status, 'pending');
    expect(await h.shown('a', 'title'), 'Mine');

    await h.outbox.flush();
    expect(server.patched, [('a', 1), ('a', 1)]);
    expect(server.valuesOf('title')['a'], 'Mine');
    expect(await h.entries(), isEmpty);
  });

  test('to a conflict keeps the edit waiting and asks nothing', () async {
    final (server, h) = await _app();
    server.change('a', {'title': 'Theirs'});
    server.patches.answerOnce((
      409,
      {
        'detail': {'error': 'revision_conflict'},
      },
    ));
    await h.editTrack('a', {'title': 'Mine'});

    await h.outbox.flush();
    expect((await h.entries()).single.status, 'pending');
  });
}

/// An app whose edit of the first album the server refused, its disk full.
Future<(EditServer, EditOutboxHarness, String)> _keptBatch({
  bool forAppLifecycle = false,
}) async {
  final server = EditServer();
  final h = await EditOutboxHarness.onServer(
    testDatabase(),
    server,
    overrides: [
      if (forAppLifecycle) ...[
        capabilitiesProvider.overrideWithValue(iPhoneDevice),
        historySyncTriggersProvider.overrideWithValue(
          HistorySyncTriggers(request: (_) {}, timer: ManualTimers().call),
        ),
        recoveryServiceProvider.overrideWith(NoRecovery.new),
      ],
    ],
  );
  final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
  server.answerOnce(diskFull);
  await h.outbox.flush();
  return (server, h, id);
}

void _sendAgainTests() {
  test('goes with Sync now, and with no sync that runs by itself', () async {
    final (server, h, id) = await _keptBatch();
    await h.sync();
    await h.container.read(trackSyncProvider.notifier).syncFresh();
    await h.outbox.sendBatches();
    expect(server.batches, hasLength(1));

    h.container.listen(librarySyncRequestProvider, (_, _) {});
    await h.container.read(librarySyncRequestProvider.notifier).syncNow();
    await h.outbox.sendBatches();

    expect(server.saved, [id]);
    expect(await h.entries(), isEmpty);
  });

  test('goes once the app comes back, not when it is left', () async {
    final (server, h, id) = await _keptBatch(forAppLifecycle: true);
    final lifecycle = h.container.read(appLifecycleServiceProvider);
    lifecycle.changed(AppLifecycleState.paused);
    await h.outbox.flush();
    expect(server.batches, hasLength(1));

    lifecycle.changed(AppLifecycleState.resumed);
    await h.outbox.flush();

    expect(server.saved, [id]);
    expect(await h.entries(), isEmpty);
  });
}

void _stopTests() {
  /// Whether the flush of [token] went on to what follows it, and its answer.
  Future<(bool, int?)> flushThen(EditOutboxHarness h, String token) async {
    var ran = false;
    final result = await h.outbox.flushTrackEditsThen(token, () async {
      ran = true;
      return 1;
    });
    return (ran, result);
  }

  Future<String> verified(EditOutboxHarness h) =>
      h.container.read(serverBindingGateProvider).awaitVerified();

  test('by a reset while the last edit is sent stops what follows', () async {
    final (server, h) = await _app();
    await h.editTrack('a', {'title': 'Mine'});
    final token = await verified(h);
    final held = server.patches.holdOnce();

    final flushed = flushThen(h, token);
    await held.arrived;
    await ServerBindingRepository(h.db).fence();
    held.release();

    expect(await flushed, (false, null));
  });

  test('by a reset before an edit is taken stops what follows', () async {
    final (server, h) = await _app();
    await h.editTrack('a', {'title': 'Mine'});
    final token = await verified(h);
    await ServerBindingRepository(h.db).fence();

    expect(await flushThen(h, token), (false, null));
    expect(server.patched, isEmpty);
  });

  test(
    'by going offline while the last edit is sent stops what follows',
    () async {
      final (server, h) = await _app();
      await h.editTrack('a', {'title': 'Mine'});
      final token = await verified(h);
      final held = server.patches.holdOnce();

      final flushed = flushThen(h, token);
      await held.arrived;
      h.offline = true;
      held.release();

      expect(await flushed, (false, null));
      expect(await h.entries(), isEmpty);
    },
  );

  test(
    'by going offline while the connection fails stops what follows',
    () async {
      final (server, h) = await _app();
      await h.editTrack('a', {'title': 'Mine'});
      final token = await verified(h);
      final held = server.patches.holdOnce();
      server.patches.loseAnswerOnce(saved: false);

      final flushed = flushThen(h, token);
      await held.arrived;
      h.offline = true;
      held.release((503, {'detail': 'Busy.'}));

      expect(await flushed, (false, null));
      expect(await h.entries(), hasLength(1));
    },
  );

  test('by going offline stops what follows', () async {
    final (server, h) = await _app();
    await h.editTrack('a', {'title': 'Mine'});
    final token = await verified(h);
    h.offline = true;

    expect(await flushThen(h, token), (false, null));
    expect(server.patched, isEmpty);
    expect((await h.entries()).single.sent, isFalse);
  });
}

void _sessionEndTests() {
  test('while a conflict is answered throws nothing', () async {
    final (server, h) = await _app();
    server.change('a', {'title': 'Theirs'});
    await h.editTrack('a', {'title': 'Mine'});
    await h.outbox.flush();
    final conflict = (await h.entries()).single;
    expect(conflict.status, 'conflicted');

    final answered = h.outbox.resolveKeepMine(conflict.id);
    h.container.dispose();

    await expectLater(answered, completes);
    expect((await h.entries()).single.status, 'pending');
  });
}
