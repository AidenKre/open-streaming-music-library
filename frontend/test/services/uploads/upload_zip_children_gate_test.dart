// "Files in this archive", and the review page's read of a batch, must not
// wait for the server check without a limit. Each behaves like a person's
// own action:
//  * a check in flight (returning to the app re-checks the server) is waited
//    for, within the gate's one bound, and the list loads when it passes;
//  * a different server, no session, signed out, or offline while the
//    server is still verified: the read fails at once, with the reason, and
//    sends nothing;
//  * a check that does not pass within the bound (also: offline after a
//    re-check has failed): the read fails at the bound.
// The page then shows its failure view instead of a spinner. Every other
// caller of `listItems` waits without a limit (uploads_api_test,
// "listItems sends nothing while the gate is unverified, then goes").
//
// The real API over a real gate and the real token client; an in-memory
// transport.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/gated_send.dart';
import 'package:frontend/api/server_identity_api.dart';
import 'package:frontend/api/token_permit.dart';
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/uploads/upload_duplicate_decisions.dart';
import 'package:frontend/services/uploads/upload_polling.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/upload_zip_children.dart';
import 'package:http/http.dart' as http;

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/stamped_server.dart';
import '../../helpers/test_credentials.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart';
import '../../helpers/zip_children_load_all.dart';

const _batch = '22222222-2222-4222-8222-222222222222';

/// Records what reaches the wire; answers one page: the archive and one of
/// its files.
class _Wire extends http.BaseClient {
  final requests = <http.BaseRequest>[];
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    return http.StreamedResponse(
      Stream.value(
        utf8.encode(
          jsonEncode({
            'items': [
              {...itemJson('zip', batchUuid: _batch, state: 'expanded')},
              {
                ...itemJson('c1', batchUuid: _batch, state: 'review_ready'),
                'parent_item_uuid': 'zip',
              },
            ],
            'next_after': null,
          }),
        ),
      ),
      200,
      headers: {
        'content-type': 'application/json',
        'x-server-instance-id': boundInstance,
      },
    );
  }
}

/// The gate's answer, refused on demand after the gate's own check (a
/// verification lost between the check and the send).
class _Permit implements TokenPermit {
  _Permit(this.gate);
  final ServerBindingGate gate;
  bool refuse = false;
  @override
  bool allowsTokenTo(Uri url) => !refuse && gate.allowsTokenTo(url);
  @override
  Future<void> verdictSettled() => gate.verdictSettled();
}

/// The review model's duplicate decisions; the snapshot never asks them.
class _NoDecisions extends Fake implements UploadDuplicateDecisions {}

/// Things that happen one after another; the n-th is awaited by its index,
/// before or after it happened.
class _Signals<T> {
  final _seen = <Completer<T>>[];
  int count = 0;

  Completer<T> _at(int i) {
    while (_seen.length <= i) {
      _seen.add(Completer<T>());
    }
    return _seen[i];
  }

  void add(T value) => _at(count++).complete(value);

  /// The next one after those seen so far: take it before the action that
  /// causes it.
  Future<T> next() => _at(count).future;
}

/// The gate's timers, fired by hand only; a bounded wait
/// ([ServerBindingGate.tokenWaitBound]) is signalled when it is registered.
/// The gate subscribes to its states before it creates that timer, so the
/// signal means the wait is listening.
class _GateTimers {
  final timers = ManualTimers();
  final bounds = _Signals<void>();

  Timer call(Duration d, void Function() f) {
    final t = timers.call(d, f);
    if (d == ServerBindingGate.tokenWaitBound) bounds.add(null);
    return t;
  }

  /// The bounded waits still running.
  int get activeBounds => [
    for (final t in timers.active)
      if (t.duration == ServerBindingGate.tokenWaitBound) t,
  ].length;
}

/// A read under way, its outcome handled at once: [outcome] is null after a
/// success, else the error; [done] says whether it has ended.
class _Read {
  _Read(Future<void> read) {
    outcome = read.then<Object?>((_) => null, onError: (Object e) => e);
    unawaited(outcome.whenComplete(() => done = true));
  }
  late final Future<Object?> outcome;
  bool done = false;
}

/// Starts a read that must fail without waiting for a verdict, and returns
/// its error. Fails the test if the read registers a bounded wait instead.
Future<Object?> _refusedAtOnce(
  _GateTimers gateTimers,
  List<_Read> reads,
  Future<void> Function() start,
) async {
  final before = gateTimers.bounds.count;
  final waitBegan = gateTimers.bounds.next();
  final read = _Read(start());
  reads.add(read);
  await Future.any<Object?>([read.outcome, waitBegan]);
  expect(
    gateTimers.bounds.count,
    before,
    reason: 'no wait: no verdict is coming',
  );
  expect(read.done, isTrue);
  return read.outcome;
}

Matcher refused(BindingRefusal why) =>
    isA<BindingNotVerified>().having((e) => e.reason, 'reason', why);

void main() {
  group('the archive list', () {
    late AppDatabase db;
    late ServerBindingGate gate;
    late _GateTimers gateTimers;
    // Each probe the gate asks for, published on entry with its held answer.
    late _Signals<Completer<ServerIdentity>> probes;
    late List<Completer<ServerIdentity>> held;
    late List<_Read> reads;
    late _Permit permit;
    late _Wire wire;
    late UploadsApi api;
    late UploadZipChildren children;
    late bool offline;

    Future<void> verify() async {
      final entry = probes.next();
      final attempt = gate.startConnection('http://s');
      (await entry).complete(const ServerIdentity(boundInstance));
      await attempt;
      expect(gate.state, isA<BindingVerified>());
    }

    setUp(() async {
      db = testDatabase();
      await seedTestBinding(db, baseUrl: 'http://s', instanceId: boundInstance);
      offline = false;
      gateTimers = _GateTimers();
      probes = _Signals();
      held = [];
      reads = [];
      gate = ServerBindingGate(
        repository: ServerBindingRepository(db),
        signedInUserId: testUserId,
        probe: ({required String baseUrl, required bool reportOffline}) {
          final answer = Completer<ServerIdentity>();
          held.add(answer);
          probes.add(answer);
          return answer.future;
        },
        backoff: BackoffSchedule(jitter: 0),
        timer: gateTimers.call,
        isOffline: () => offline,
      );
      permit = _Permit(gate);
      wire = _Wire();
      final client = testApiClient(
        'http://s',
        AuthenticatedClient(wire, testCredentials, permit: permit),
      );
      api = UploadsApi(
        api: client.withInstanceCheck(
          ServerBindingRepository(db).checkServedBy,
        ),
        gate: gate,
      );
      children = UploadZipChildren(api);
      // Runs before the database closes (registered after it).
      addTearDown(() async {
        gate.dispose();
        for (final answer in held) {
          if (!answer.isCompleted) {
            answer.completeError(StateError('the test ended'));
          }
        }
        await Future.wait([for (final r in reads) r.outcome]);
      });
    });

    _Read load() {
      final read = _Read(children.loadAll(_batch, 'zip'));
      reads.add(read);
      return read;
    }

    /// A server check in flight: its probe has been asked and is held, and
    /// a list read waits for it within the bound, with nothing sent.
    Future<
      ({Future<void> attempt, Completer<ServerIdentity> probe, _Read read})
    >
    readDuringCheck() async {
      final entry = probes.next();
      final attempt = gate.startConnection('http://s');
      final probe = await entry;
      expect(gate.state, isA<BindingVerifying>());
      final waitBegan = gateTimers.bounds.next();
      final read = load();
      await Future.any<Object?>([waitBegan, read.outcome]);
      expect(read.done, isFalse, reason: 'it waits for the check');
      expect(gateTimers.activeBounds, 1);
      expect(wire.requests, isEmpty, reason: 'nothing is sent meanwhile');
      return (attempt: attempt, probe: probe, read: read);
    }

    test('a server check in flight that passes: the list waits for it, then '
        'loads; no error', () async {
      final c = await readDuringCheck();

      c.probe.complete(const ServerIdentity(boundInstance));
      await c.attempt;
      expect(gate.state, isA<BindingVerified>());
      expect(await c.read.outcome, isNull);
      expect(c.read.done, isTrue);
      expect(wire.requests, hasLength(1));
    });

    test('a failed check: the list keeps waiting, and loads when a later '
        'check passes', () async {
      final c = await readDuringCheck();

      final failed = gate.states.firstWhere((s) => s is BindingUnverified);
      c.probe.completeError(StateError('probe failed'));
      await c.attempt;
      await failed; // the wait has seen the failed verdict
      expect(gate.state, isA<BindingUnverified>());
      expect(gateTimers.activeBounds, 1, reason: 'a retry may still pass');
      expect(c.read.done, isFalse, reason: 'a retry may still pass');
      expect(wire.requests, isEmpty);

      final retry = probes.next();
      final again = gate.startConnection('http://s'); // a new check
      final probe = await retry;
      expect(probe, isNot(same(c.probe)));
      probe.complete(const ServerIdentity(boundInstance));
      await again;
      expect(await c.read.outcome, isNull);
      expect(wire.requests, hasLength(1));
      expect(gateTimers.bounds.count, 1, reason: 'one bound for the read');
    });

    test('a check that does not pass within the bound: the list fails when '
        'the bound passes, nothing sent', () async {
      final c = await readDuringCheck();

      gateTimers.timers.fire(ServerBindingGate.tokenWaitBound);
      expect(await c.read.outcome, refused(BindingRefusal.notYet));
      expect(wire.requests, isEmpty);
    });

    test('a check in flight that ends at a different server: the list fails '
        'the moment the verdict lands, nothing sent', () async {
      final c = await readDuringCheck();

      c.probe.complete(const ServerIdentity(otherInstance));
      await c.attempt;
      expect(gate.state, isA<BindingDifferentServer>());
      expect(await c.read.outcome, refused(BindingRefusal.differentServer));
      expect(wire.requests, isEmpty);
    });

    test(
      'offline (the server was verified): fails at once, nothing sent',
      () async {
        await verify();
        offline = true;

        expect(
          await _refusedAtOnce(
            gateTimers,
            reads,
            () => children.loadAll(_batch, 'zip'),
          ),
          refused(BindingRefusal.notYet),
        );
        expect(wire.requests, isEmpty);
      },
    );

    test('a different server answers: fails at once and says so, nothing '
        'sent', () async {
      final entry = probes.next();
      final attempt = gate.startConnection('http://s');
      (await entry).complete(const ServerIdentity(otherInstance));
      await attempt;
      expect(gate.state, isA<BindingDifferentServer>());

      expect(
        await _refusedAtOnce(
          gateTimers,
          reads,
          () => children.loadAll(_batch, 'zip'),
        ),
        refused(BindingRefusal.differentServer),
      );
      expect(wire.requests, isEmpty);
    });

    test('signed out: fails at once and says so, nothing sent', () async {
      await verify();
      gate.closeSignedOut();

      expect(
        await _refusedAtOnce(
          gateTimers,
          reads,
          () => children.loadAll(_batch, 'zip'),
        ),
        refused(BindingRefusal.noSession),
      );
      expect(wire.requests, isEmpty);
    });

    test('no session for this binding: fails at once and says so, nothing '
        'sent', () async {
      final noSession = ServerBindingGate(
        repository: ServerBindingRepository(db),
        signedInUserId: null,
        probe: ({required String baseUrl, required bool reportOffline}) async =>
            const ServerIdentity(boundInstance),
        backoff: BackoffSchedule(jitter: 0),
        timer: gateTimers.call,
      );
      addTearDown(noSession.dispose);
      await noSession.startConnection('http://s');
      expect(noSession.state, isA<BindingNoSession>());
      final client = testApiClient(
        'http://s',
        AuthenticatedClient(wire, testCredentials, permit: noSession),
      );

      expect(
        await _refusedAtOnce(
          gateTimers,
          reads,
          () => UploadZipChildren(
            UploadsApi(api: client, gate: noSession),
          ).loadAll(_batch, 'zip'),
        ),
        refused(BindingRefusal.noSession),
      );
      expect(wire.requests, isEmpty);
    });

    // The calls that wait keep the token client's own error: the upload
    // manager reads it as "nothing was sent, leave the rows as they were".
    // Only the read that does not wait turns it into "not verified".
    test('a call that waits keeps the raw withheld-token error (verified but '
        'offline), nothing sent', () async {
      await verify();
      offline = true;

      await expectLater(
        api.getItem('c1'),
        throwsA(isA<TokenWithheldException>()),
      );
      await expectLater(
        api.listItems(_batch),
        throwsA(isA<TokenWithheldException>()),
      );
      expect(wire.requests, isEmpty);
    });

    test('the bounded read asked directly (the review page\'s form), offline: '
        'fails at once, nothing sent', () async {
      await verify();
      offline = true;

      expect(
        await _refusedAtOnce(
          gateTimers,
          reads,
          () => api.listItems(_batch, wait: BindingWait.forPendingVerdict),
        ),
        refused(BindingRefusal.notYet),
      );
      expect(wire.requests, isEmpty);
    });

    test('the token withheld at the send (the check was lost in between) '
        'reads as not verified, nothing sent', () async {
      await verify();
      permit.refuse = true;

      expect(
        await _refusedAtOnce(
          gateTimers,
          reads,
          () => children.loadAll(_batch, 'zip'),
        ),
        refused(BindingRefusal.notYet),
      );
      expect(wire.requests, isEmpty);
    });

    test(
      'control: verified and online, the pages are read with the token',
      () async {
        await verify();

        final zip = await children.loadAll(_batch, 'zip');
        expect([for (final c in zip.children) c.itemUuid], ['c1']);
        expect(wire.requests, hasLength(1));
        expect(wire.requests.single.url.path, '/tracks/uploads/$_batch/items');
        expect(
          wire.requests.single.headers['Authorization'],
          'Bearer ${testCredentials.sessionToken}',
        );
      },
    );
  });

  _reviewPageRead();

  group('who asks how', () {
    test(
      'the archive list asks for every page as a person\'s own action',
      () async {
        final api = FakeUploadsApi();
        api.onListItems = (batch, after) async => UploadItemPage.fromJson({
          'items': <Object>[],
          'next_after': after == null ? 'k1' : null,
        });
        await UploadZipChildren(api).loadAll('b-1', 'zip');
        expect(api.listItemsWaits, [
          BindingWait.forPendingVerdict,
          BindingWait.forPendingVerdict,
        ]);
      },
    );

    test("the review page's read asks for every page the same way", () async {
      final h = await UploadHarness.create();
      addTearDown(h.dispose);
      await h.verify();
      h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
        'items': <Object>[],
        'next_after': after == null ? 'k1' : null,
      });
      final review = UploadReview(
        api: h.api,
        intents: h.store,
        binding: h.binding,
        manager: h.manager,
        decisions: _NoDecisions(),
      );
      await review.snapshot('b-1');

      expect(h.api.calls.where((c) => c == 'listItems b-1'), hasLength(2));
      expect(h.api.listItemsWaits, [
        BindingWait.forPendingVerdict,
        BindingWait.forPendingVerdict,
      ]);
    });

    test("the upload manager's own reads of the item pages still wait "
        'without a limit', () async {
      final visible = ValueNotifier(false);
      addTearDown(visible.dispose); // after the manager's disposal
      final h = await UploadHarness.create(visible: visible);
      addTearDown(h.dispose);
      h.api.onListBatches = (after) async => UploadBatchPage.fromJson({
        'batches': [batchJson('b-9')],
        'next_after': null,
      });
      await h.verify();
      visible.value = true;
      await h.manager.idle();

      expect(h.api.calls, contains('listItems b-9'));
      expect(h.api.listItemsWaits, everyElement(BindingWait.untilVerified));
    });

    test(
      "the upload manager's status poll still waits without a limit",
      () async {
        final visible = ValueNotifier(false);
        addTearDown(visible.dispose); // after the manager's disposal
        final h = await UploadHarness.create(visible: visible);
        addTearDown(h.dispose);
        await h.verify();
        // The page opens: the server lists no batch and no row here is polled.
        visible.value = true;
        await h.manager.idle();
        expect(h.api.calls, contains('listBatches'));
        expect(h.api.listItemsWaits, isEmpty, reason: 'no item page was read');

        await h.store.insertAll(h.token, [
          newIntent('u-2', batch: 'u-1'),
        ], state: .validating);
        h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
          'items': [itemJson('u-2', batchUuid: batch, state: 'validating')],
          'next_after': null,
        });
        expect(
          [
            for (final t in h.timers.active)
              if (t.duration == UploadPolling.visibleInterval) t,
          ],
          hasLength(1),
          reason: 'the poll timer the page entry armed',
        );
        h.timers.fire(UploadPolling.visibleInterval);
        await h.manager.idle();

        expect(h.api.calls, contains('listItems u-1'));
        expect(h.api.listItemsWaits, [BindingWait.untilVerified]);
      },
    );
  });
}

void _reviewPageRead() {
  group("the review page's read of a batch", () {
    late UploadHarness h;
    late _GateTimers gateTimers;
    late ControlledGate g;
    late List<_Read> reads;
    late _Wire reviewWire;
    late UploadReview review;

    setUp(() async {
      h = await UploadHarness.create();
      addTearDown(() => h.dispose());
      gateTimers = _GateTimers();
      reads = [];
      // The API's own gate over the harness's database; disposed, with its
      // held probes released and the reads joined, before the harness.
      g = ControlledGate(h.db, timer: gateTimers.call);
      addTearDown(() async {
        g.dispose();
        await Future.wait([for (final r in reads) r.outcome]);
      });
      reviewWire = _Wire();
      review = UploadReview(
        api: UploadsApi(
          api: testApiClient('http://test', reviewWire),
          gate: g.gate,
        ),
        intents: h.store,
        binding: h.binding,
        manager: h.manager,
        decisions: _NoDecisions(),
      );
    });

    test(
      'a server check in flight that passes: it waits, then loads',
      () async {
        await verifyGate(g, url: 'http://test', instanceId: h.instanceId);
        final after = g.probeSequence;
        final attempt = g.gate.startConnection('http://test'); // a resume
        final probe = await g.nextProbe(after: after, url: 'http://test');

        final waitBegan = gateTimers.bounds.next();
        final read = _Read(review.snapshot(_batch));
        reads.add(read);
        await Future.any<Object?>([waitBegan, read.outcome]);
        expect(read.done, isFalse, reason: 'it waits for the check');
        expect(gateTimers.activeBounds, 1);
        expect(reviewWire.requests, isEmpty);

        probe.respond(h.instanceId);
        await attempt;
        expect(await read.outcome, isNull);
        expect(read.done, isTrue);
        expect(reviewWire.requests, hasLength(1));
        expect(
          reviewWire.requests.single.url.path,
          '/tracks/uploads/$_batch/items',
        );
      },
    );

    test('a check that does not pass within the bound: it fails when the '
        'bound passes, nothing sent', () async {
      await verifyGate(g, url: 'http://test', instanceId: h.instanceId);
      final after = g.probeSequence;
      unawaited(g.gate.startConnection('http://test'));
      await g.nextProbe(after: after, url: 'http://test'); // never answered

      final waitBegan = gateTimers.bounds.next();
      final read = _Read(review.snapshot(_batch));
      reads.add(read);
      await Future.any<Object?>([waitBegan, read.outcome]);
      expect(read.done, isFalse, reason: 'it waits for the check');

      gateTimers.timers.fire(ServerBindingGate.tokenWaitBound);
      expect(await read.outcome, refused(BindingRefusal.notYet));
      expect(reviewWire.requests, isEmpty);
    });

    test('a different server answers: fails at once and says so, nothing '
        'sent', () async {
      await verifyGate(g, url: 'http://test', instanceId: h.instanceId);
      final after = g.probeSequence;
      final attempt = g.gate.startConnection('http://test');
      (await g.nextProbe(
        after: after,
        url: 'http://test',
      )).respond(otherInstance);
      await attempt;
      expect(g.gate.state, isA<BindingDifferentServer>());

      expect(
        await _refusedAtOnce(gateTimers, reads, () => review.snapshot(_batch)),
        refused(BindingRefusal.differentServer),
      );
      expect(reviewWire.requests, isEmpty);
    });

    test('signed out: fails at once and says so, nothing sent', () async {
      await verifyGate(g, url: 'http://test', instanceId: h.instanceId);
      g.gate.closeSignedOut();

      expect(
        await _refusedAtOnce(gateTimers, reads, () => review.snapshot(_batch)),
        refused(BindingRefusal.noSession),
      );
      expect(reviewWire.requests, isEmpty);
    });
  });
}
