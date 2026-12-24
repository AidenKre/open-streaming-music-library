// At the sync entry points, TrackSyncNotifier's runs await the binding gate
// before their first request and write with the gate's verified token (the
// session's onSessionActivated sync and the conversion settle's syncFresh go
// through these same entry points).
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/server_binding.dart';
import '../helpers/stamped_server.dart' show seedTrackRow;
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  late AppDatabase db;
  late ControlledGate controlled;
  late ProviderContainer c;
  late int changeRequests;
  late ApiClient api;

  /// The server's final refusal sentence for the changes pull, or null for a
  /// normal answer.
  String? refusal;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = testDatabase(closeAtEnd: false);
    await seedTestBinding(db, baseUrl: 'http://s');
    controlled = ControlledGate(db);
    changeRequests = 0;
    refusal = null;
    api = testApiClient(
      'http://s',
      MockClient((req) async {
        changeRequests++;
        final sentence = refusal;
        if (sentence != null) {
          return http.Response(
            jsonEncode({
              'detail': {
                'error': 'library_folder_unusable',
                'message': sentence,
                'retryable': false,
              },
            }),
            503,
            headers: {'content-type': 'application/json'},
          );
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
      }),
    );
    c = testContainer(
      db: db,
      api: api,
      gate: controlled.gate,
      offline: false,
      overrides: [tracksApiProvider.overrideWithValue(TracksApi(api: api))],
      disposeAtEnd: false,
    );
    await c.read(trackSyncProvider.future);
  });

  tearDown(() async {
    controlled.dispose();
    c.dispose();
    await db.close();
  });

  // syncFresh is user-facing (Convert) and documented as bounded: with no
  // verified connection it reports failure now instead of waiting on the gate
  // (or on a run that waits on it).
  test('syncFresh fails fast while the connection is not verified', () async {
    final background = c.read(trackSyncProvider.notifier).sync(); // waits
    await pumpEventQueue();
    var done = false;
    final fresh = c
        .read(trackSyncProvider.notifier)
        .syncFresh()
        .whenComplete(() => done = true);
    await pumpEventQueue();
    expect(done, isTrue);
    expect(await fresh, isFalse);
    expect(changeRequests, 0);

    await verifyGate(controlled, url: 'http://s', instanceId: 'inst-1');
    await background;
  });

  test('a sync waits for verification before its first request', () async {
    final sync = c.read(trackSyncProvider.notifier).sync();
    await pumpEventQueue();
    expect(changeRequests, 0);

    await verifyGate(controlled, url: 'http://s', instanceId: 'inst-1');
    await sync;
    expect(changeRequests, 1);
    expect(c.read(trackSyncProvider).value!.library, const NoSyncLine());
  });

  // The "sync in flight" claim is taken before the sync waits for
  // verification, so a second run asked meanwhile is refused at once instead
  // of queueing at the gate behind it.
  test('a refresh asked while a sync waits for verification is refused at '
      'once and sends nothing', () async {
    final notifier = c.read(trackSyncProvider.notifier);
    final sync = notifier.sync(); // waits for verification
    var done = false;
    final refresh = notifier.refreshTrack('u1').whenComplete(() => done = true);
    await pumpEventQueue();
    expect(done, isTrue, reason: 'refused without waiting for the verdict');
    expect(await refresh, isFalse);
    expect(changeRequests, 0);

    await verifyGate(controlled, url: 'http://s', instanceId: 'inst-1');
    await sync;
    expect(changeRequests, 1, reason: "only the sync's pull was sent");
  });

  // The wait for verification comes before "syncing" is published and is not
  // made holding the edit lock, so nothing shows a sync and an edit is saved
  // meanwhile.
  test('while a sync waits for verification, nothing shows it syncing and '
      'an edit is saved', () async {
    await seedTrackRow(db, 'u1');
    final published = <TrackSyncState>[];
    c.listen<AsyncValue<TrackSyncState>>(trackSyncProvider, (_, next) {
      final value = next.value;
      if (value != null) published.add(value);
    });
    final sync = c.read(trackSyncProvider.notifier).sync(); // waits
    await pumpEventQueue();
    expect(published.where((s) => s.isSyncing), isEmpty);

    var saved = false;
    unawaited(
      c
          .read(editOutboxProvider)
          .enqueue(
            uuidId: 'u1',
            edit: const MetadataEdit.empty().set('title', 'Mine'),
            writeMode: EditWriteMode.dbOnly,
            baseRevision: 5,
          )
          .then((_) => saved = true),
    );
    await pumpEventQueue();
    expect(
      saved,
      isTrue,
      reason: "the edit waited for the sync's verification",
    );
    expect(await db.select(db.pendingEdits).get(), hasLength(1));

    await verifyGate(controlled, url: 'http://s', instanceId: 'inst-1');
    await sync;
    expect(published.where((s) => s.library is SyncingLine), isNotEmpty);
    expect(published.last.isSyncing, isFalse);
  });

  test('a different server never receives a sync request', () async {
    final sync = c.read(trackSyncProvider.notifier).sync();
    // Bound to inst-1 first, then a different server answers.
    await verifyGate(controlled, url: 'http://s', instanceId: 'inst-1');
    await sync;
    expect(changeRequests, 1);

    await verifyGate(controlled, url: 'http://s', instanceId: 'inst-2');
    expect(controlled.gate.state, isA<BindingDifferentServer>());
    unawaited(c.read(trackSyncProvider.notifier).sync());
    await pumpEventQueue();
    expect(changeRequests, 1);
  });

  // Every app resume (each window refocus on the desktop) re-probes the gate. A
  // user's own fresh sync (Convert) waits out that pending verdict instead of
  // failing "not connected" at once; the background syncFresh keeps failing
  // fast.
  group('a re-probe in flight (app resume)', () {
    /// The re-probe's held probe and its connection, which a case awaits
    /// after answering the probe.
    late ProbeTicket reprobe;
    late Future<void> reconnecting;

    Future<void> verifyThenReprobe() async {
      await verifyGate(controlled, url: 'http://s', instanceId: 'inst-1');
      await controlled.gate.awaitVerified();
      final after = controlled.probeSequence;
      reconnecting = controlled.gate.startConnection('http://s');
      reprobe = await controlled.nextProbe(after: after, url: 'http://s');
      expect(controlled.gate.state, isA<BindingVerifying>());
    }

    test("a user's fresh sync waits for the verdict, then runs", () async {
      await verifyThenReprobe();
      var done = false;
      final fresh = c
          .read(trackSyncProvider.notifier)
          .syncFreshForUserAction()
          .whenComplete(() => done = true);
      await pumpEventQueue();
      expect(done, isFalse, reason: 'waits for the pending verdict');
      reprobe.respond('inst-1');
      await reconnecting;
      expect(await fresh, const NoSyncLine());
      expect(changeRequests, 1);
    });

    test(
      "a user's fresh sync fails when the verdict is a different server",
      () async {
        await verifyThenReprobe();
        final fresh = c
            .read(trackSyncProvider.notifier)
            .syncFreshForUserAction();
        await pumpEventQueue();
        reprobe.respond('inst-2');
        await reconnecting;
        expect(await fresh, isNull);
        expect(changeRequests, 0);
      },
    );

    test('the background fresh sync still fails at once', () async {
      await verifyThenReprobe();
      expect(await c.read(trackSyncProvider.notifier).syncFresh(), isFalse);
      expect(changeRequests, 0);
      reprobe.respond('inst-1');
      await reconnecting;
    });
  });

  // A final refusal is "refused" only when the library run finished during
  // the call; one an earlier run left says nothing about a call that ran none.
  group('a library sync refused by the server', () {
    const sentence =
        "This account's music folder on the server is not "
        "usable. The server's admin needs to fix it.";

    test("a user's fresh sync the server refuses is refused, with its "
        'sentence', () async {
      await verifyGate(controlled, url: 'http://s', instanceId: 'inst-1');
      await controlled.gate.awaitVerified();
      refusal = sentence;
      final outcome = await c
          .read(trackSyncProvider.notifier)
          .syncFreshForUserAction();
      expect(outcome, const SyncRefusedLine(sentence));
      expect(changeRequests, 1);
      expect(
        c.read(trackSyncProvider).value!.library,
        const SyncRefusedLine(sentence),
      );
    });

    test('a refusal left by an earlier run does not make a call that ran no '
        'sync refused', () async {
      await verifyGate(controlled, url: 'http://s', instanceId: 'inst-1');
      await controlled.gate.awaitVerified();
      refusal = sentence;
      await c.read(trackSyncProvider.notifier).sync();
      expect(
        c.read(trackSyncProvider).value!.library,
        const SyncRefusedLine(sentence),
      );
      expect(changeRequests, 1);

      // A different server answers: the gate settles not verified.
      await verifyGate(controlled, url: 'http://s', instanceId: 'inst-2');
      expect(controlled.gate.state, isA<BindingDifferentServer>());
      final outcome = await c
          .read(trackSyncProvider.notifier)
          .syncFreshForUserAction();
      expect(outcome, isNull);
      expect(changeRequests, 1, reason: 'no run happened');
    });
  });

  test('syncFresh runs once the connection is verified', () async {
    // Before verification it fails fast with no request (see above).
    expect(await c.read(trackSyncProvider.notifier).syncFresh(), isFalse);
    expect(changeRequests, 0);
    await verifyGate(controlled, url: 'http://s', instanceId: 'inst-1');
    await controlled.gate.awaitVerified();
    expect(await c.read(trackSyncProvider.notifier).syncFresh(), isTrue);
    expect(changeRequests, 1);
  });
}
