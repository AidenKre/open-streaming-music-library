// How a request waits for the check of the server: the waiting rules of
// `sendWhenVerified`, and a table with one line for each call of the three
// APIs that send through it.
//
// Tests of the bound run on fake time; the gate's own retry timers never fire.
// No real network: an in-memory transport that records what reaches it.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/gated_send.dart';
import 'package:frontend/api/lastfm_api.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/known_files_dtos.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/server_binding_gate.dart';

import '../helpers/memory_upload_source.dart';
import '../helpers/server_binding.dart';
import '../helpers/spy_inner_client.dart';
import '../helpers/stamped_server.dart';
import '../helpers/test_database.dart';

const _bound = ServerBindingGate.tokenWaitBound;
const _tick = Duration(milliseconds: 1);
final _url = Uri.parse('http://s');

void main() {
  _boundTests();
  _failFastTests();
  _pendingVerdictTests();
  _refusedActionTests();
  _untilVerifiedTests();
  _offlineTests();
  _tableTests();
}

/// A check that runs: the probe it asks for, and its end.
typedef _Check = ({Future<ProbeTicket> probe, Future<void> done});

/// A bound device whose server check the test answers, and what was sent.
class _Rig {
  _Rig(this.db, this.controlled);

  final AppDatabase db;
  final ControlledGate controlled;
  int sent = 0;
  bool offline = false;

  ServerBindingGate get gate => controlled.gate;

  Future<void> verify() async {
    await verifyGate(controlled, url: 'http://s', instanceId: boundInstance);
    expect(gate.state, isA<BindingVerified>());
  }

  /// Starts a check; [answer] or [failCheck] ends it.
  _Check startCheck() {
    final after = controlled.probeSequence;
    return (
      probe: controlled.nextProbe(after: after, url: 'http://s'),
      done: gate.startConnection('http://s'),
    );
  }

  Future<void> answer(_Check check, String instanceId) async {
    (await check.probe).respond(instanceId);
    await check.done;
  }

  Future<void> failCheck(_Check check) async {
    (await check.probe).fail(StateError('probe failed'));
    await check.done;
  }

  /// A send that waits as [wait] says, started now.
  _Outcome send(BindingWait wait, {Uri? url, Future<void>? abort}) => _Outcome(
    sendWhenVerified<void>(
      gate,
      () async => sent++,
      wait: wait,
      url: url,
      abortTrigger: abort,
      abortError: abort == null ? null : const _Aborted(),
    ),
  );

  Future<void> close() async {
    controlled.dispose();
    await db.close();
  }
}

class _Aborted implements Exception {
  const _Aborted();
}

/// Records how a call ended, without awaiting it.
class _Outcome {
  _Outcome(Future<Object?> call) {
    ended = call.then<void>(
      (_) => done = true,
      onError: (Object e) {
        error = e;
        done = true;
      },
    );
  }
  late final Future<void> ended;
  bool done = false;
  Object? error;
}

/// The caller closes it: inside `tester.runAsync` in a widget test.
Future<_Rig> _openRig({
  int? signedInUserId = testUserId,
  Timer Function(Duration, void Function())? timer,
}) async {
  final db = testDatabase(closeAtEnd: false);
  await seedTestBinding(db, baseUrl: 'http://s', instanceId: boundInstance);
  late final _Rig rig;
  rig = _Rig(
    db,
    ControlledGate(
      db,
      signedInUserId: signedInUserId,
      timer: timer,
      isOffline: () => rig.offline,
    ),
  );
  return rig;
}

Future<_Rig> _rig({int? signedInUserId = testUserId}) async {
  final rig = await _openRig(signedInUserId: signedInUserId);
  addTearDown(rig.close);
  return rig;
}

Matcher _refused(BindingRefusal why) =>
    isA<BindingNotVerified>().having((e) => e.reason, 'reason', why);

/// Asserts that [out] has ended as refused for [why], without waiting for it.
Future<void> _expectRefusedNow(_Outcome out, BindingRefusal why) async {
  await pumpEventQueue();
  expect(out.done, isTrue, reason: 'refused at once, not after a wait');
  expect(out.error, _refused(why));
}

/// A user's own action on fake time: only the gate's wait bound can fire.
Future<_Rig> _openBoundRig() => _openRig(timer: boundOnlyGateTimer);

void _boundTests() {
  group('the wait for a pending verdict is bounded', () {
    testWidgets(
      'a pending check: the action waits exactly the gate\'s bound, '
      'then is refused; nothing is sent, not even when the check passes later',
      (tester) async {
        late _Rig rig;
        late _Check check;
        await tester.runAsync(() async {
          rig = await _openBoundRig();
          check = rig.startCheck();
          await check.probe;
          expect(rig.gate.state, isA<BindingVerifying>());
        });
        final out = rig.send(BindingWait.forPendingVerdict, url: _url);
        await tester.pump(_bound - _tick);
        expect(out.done, isFalse, reason: 'one millisecond before the bound');

        await tester.pump(_tick);
        expect(out.done, isTrue, reason: 'at the bound');
        expect(out.error, _refused(BindingRefusal.notYet));
        expect(rig.sent, 0);

        await tester.runAsync(() async {
          await rig.answer(check, boundInstance);
          await pumpEventQueue();
          expect(rig.gate.state, isA<BindingVerified>());
        });
        await tester.pump();
        expect(rig.sent, 0, reason: 'a refused action stays refused');
        await tester.runAsync(rig.close);
      },
    );

    testWidgets('no check started yet: the same bound, no longer', (
      tester,
    ) async {
      final rig = (await tester.runAsync(_openBoundRig))!;
      expect(rig.gate.state, isA<BindingIdle>());
      final out = rig.send(BindingWait.forPendingVerdict, url: _url);
      await tester.pump(_bound - _tick);
      expect(out.done, isFalse);

      await tester.pump(_tick);
      expect(out.error, _refused(BindingRefusal.notYet));
      expect(rig.sent, 0);
      await tester.runAsync(rig.close);
    });

    testWidgets('a failed check does not end the wait and does not start the '
        'bound again', (tester) async {
      late _Rig rig;
      late _Check check;
      await tester.runAsync(() async {
        rig = await _openBoundRig();
        check = rig.startCheck();
        await check.probe;
      });
      final out = rig.send(BindingWait.forPendingVerdict, url: _url);
      await tester.pump(const Duration(seconds: 4));
      await tester.runAsync(() async {
        await rig.failCheck(check);
        expect(rig.gate.state, isA<BindingUnverified>());
      });
      await tester.pump();
      expect(out.done, isFalse, reason: 'a retry is pending');

      await tester.pump(_bound - const Duration(seconds: 4) - _tick);
      expect(out.done, isFalse, reason: 'one millisecond before the bound');
      await tester.pump(_tick);
      expect(out.done, isTrue, reason: 'counted from the start of the wait');
      expect(out.error, _refused(BindingRefusal.notYet));
      expect(rig.sent, 0);
      await tester.runAsync(rig.close);
    });
  });
}

void _failFastTests() {
  group('a send that fails fast', () {
    const wait = BindingWait.failFast;

    test('before the first verdict it is refused; once verified a new one '
        'is sent once', () async {
      final rig = await _rig();
      await _expectRefusedNow(rig.send(wait), BindingRefusal.notYet);
      expect(rig.sent, 0);

      await rig.verify();
      await rig.send(wait).ended;
      expect(rig.sent, 1);
    });

    // The state still reads verified right after a connection starts.
    test('while a new connection starts and after its check failed it is '
        'refused as not yet, and never sent later', () async {
      final rig = await _rig();
      await rig.verify();
      final check = rig.startCheck();
      expect(rig.gate.state, isA<BindingVerified>());
      await _expectRefusedNow(rig.send(wait), BindingRefusal.notYet);

      await rig.failCheck(check);
      expect(rig.gate.state, isA<BindingUnverified>());
      await _expectRefusedNow(rig.send(wait), BindingRefusal.notYet);

      await rig.verify();
      await pumpEventQueue();
      expect(rig.sent, 0);
    });

    test('a different server is the reason given', () async {
      final rig = await _rig();
      await rig.answer(rig.startCheck(), otherInstance);
      await _expectRefusedNow(rig.send(wait), BindingRefusal.differentServer);
      expect(rig.sent, 0);
    });

    test(
      'signed out, and no session for the binding, are no session',
      () async {
        final signedOut = await _rig();
        await signedOut.verify();
        signedOut.gate.closeSignedOut();
        await _expectRefusedNow(signedOut.send(wait), BindingRefusal.noSession);

        final nobody = await _rig(signedInUserId: null);
        await nobody.gate.startConnection('http://s');
        expect(nobody.gate.state, isA<BindingNoSession>());
        await _expectRefusedNow(nobody.send(wait), BindingRefusal.noSession);
        expect(signedOut.sent + nobody.sent, 0);
      },
    );
  });
}

void _pendingVerdictTests() {
  group('a user\'s own action', () {
    const wait = BindingWait.forPendingVerdict;

    test('before the first verdict waits, then is sent once', () async {
      final rig = await _rig();
      final out = rig.send(wait, url: _url);
      await pumpEventQueue();
      expect(out.done, isFalse);

      await rig.verify();
      await out.ended;
      expect(out.error, isNull);
      expect(rig.sent, 1);
    });

    test(
      'right after a resume waits for the new check, then is sent',
      () async {
        final rig = await _rig();
        await rig.verify();
        final check = rig.startCheck();
        final out = rig.send(wait, url: _url);
        await pumpEventQueue();
        expect(out.done, isFalse, reason: 'a verdict is pending: it waits');
        expect(rig.sent, 0);

        await rig.answer(check, boundInstance);
        await out.ended;
        expect(out.error, isNull);
        expect(rig.sent, 1);
      },
    );

    test('keeps waiting through a failed check and is sent when the retry '
        'passes', () async {
      final rig = await _rig();
      final check = rig.startCheck();
      final out = rig.send(wait, url: _url);
      await rig.failCheck(check);
      await pumpEventQueue();
      expect(out.done, isFalse);

      await rig.verify();
      await out.ended;
      expect(out.error, isNull);
      expect(rig.sent, 1);
    });
  });
}

void _refusedActionTests() {
  group('a user\'s own action', () {
    const wait = BindingWait.forPendingVerdict;

    test('is refused as soon as a different server answers', () async {
      final rig = await _rig();
      final check = rig.startCheck();
      final out = rig.send(wait, url: _url);
      await rig.answer(check, otherInstance);

      await _expectRefusedNow(out, BindingRefusal.differentServer);
      expect(rig.sent, 0);
    });

    test('is refused when signed out while it waits, and not sent when the '
        'check answers after that', () async {
      final rig = await _rig();
      await rig.verify();
      final check = rig.startCheck();
      final out = rig.send(wait, url: _url);
      await pumpEventQueue();
      rig.gate.closeSignedOut();
      await _expectRefusedNow(out, BindingRefusal.noSession);

      await rig.answer(check, boundInstance);
      await pumpEventQueue();
      expect(rig.sent, 0);
    });

    test('is refused as soon as the check finds no session for the '
        'binding', () async {
      final rig = await _rig(signedInUserId: null);
      final out = rig.send(wait, url: _url);
      await pumpEventQueue();
      expect(out.done, isFalse);

      await rig.gate.startConnection('http://s');
      await _expectRefusedNow(out, BindingRefusal.noSession);
      expect(rig.sent, 0);
    });

    test('is refused when the gate is disposed while it waits', () async {
      final rig = await _rig();
      final out = rig.send(wait, url: _url);
      await pumpEventQueue();
      rig.gate.dispose();

      await _expectRefusedNow(out, BindingRefusal.notYet);
      expect(rig.sent, 0);
    });

    test('is refused at once when the verdict is already a different server, '
        'signed out or no session', () async {
      final other = await _rig();
      await other.answer(other.startCheck(), otherInstance);
      await _expectRefusedNow(
        other.send(wait, url: _url),
        BindingRefusal.differentServer,
      );

      final signedOut = await _rig();
      signedOut.gate.closeSignedOut();
      await _expectRefusedNow(
        signedOut.send(wait, url: _url),
        BindingRefusal.noSession,
      );

      final nobody = await _rig(signedInUserId: null);
      await nobody.gate.startConnection('http://s');
      await _expectRefusedNow(
        nobody.send(wait, url: _url),
        BindingRefusal.noSession,
      );
      expect(other.sent + signedOut.sent + nobody.sent, 0);
    });
  });
}

void _untilVerifiedTests() {
  group('a send that waits until the server is verified', () {
    const wait = BindingWait.untilVerified;

    test('waits through a failed check and a different server, then is sent '
        'once', () async {
      final rig = await _rig();
      final check = rig.startCheck();
      final out = rig.send(wait);
      await rig.failCheck(check);
      await rig.answer(rig.startCheck(), otherInstance);
      await pumpEventQueue();
      expect(out.done, isFalse);
      expect(rig.sent, 0);

      await rig.verify();
      await out.ended;
      expect(out.error, isNull);
      expect(rig.sent, 1);
    });

    test('an abort ends the wait with the caller\'s error, and nothing is '
        'sent once verified', () async {
      final rig = await _rig();
      final abort = Completer<void>();
      final out = rig.send(wait, abort: abort.future);
      await pumpEventQueue();
      expect(out.done, isFalse);

      abort.complete();
      await pumpEventQueue();
      expect(out.error, isA<_Aborted>());
      await rig.verify();
      await pumpEventQueue();
      expect(rig.sent, 0);
    });

    test(
      'an abort that already fired sends nothing even when verified',
      () async {
        final rig = await _rig();
        await rig.verify();
        final out = rig.send(wait, abort: Completer<void>().future);
        await out.ended;
        expect(rig.sent, 1, reason: 'a trigger that has not fired');

        final fired = rig.send(wait, abort: Future.value());
        await fired.ended;
        expect(fired.error, isA<_Aborted>());
        expect(rig.sent, 1);
      },
    );
  });
}

void _offlineTests() {
  group('a verified server while offline', () {
    test('with the server\'s address a send that fails fast and a user\'s own '
        'action are refused at once; without it the send goes out', () async {
      final rig = await _rig();
      rig.offline = true;
      await rig.verify();

      for (final wait in [
        BindingWait.failFast,
        BindingWait.forPendingVerdict,
      ]) {
        await _expectRefusedNow(
          rig.send(wait, url: _url),
          BindingRefusal.notYet,
        );
      }
      expect(rig.sent, 0);

      await rig.send(BindingWait.failFast).ended;
      expect(rig.sent, 1);
    });
  });
}

/// How a call treats a server that is not verified and online.
enum _Way {
  /// Refused at once.
  atOnce,

  /// Ends as if sent, and is not sent, not even later.
  dropped,

  /// A user's own action: waits for a pending verdict only.
  ownAction,

  /// Waits until the server is verified.
  untilVerified,
}

typedef _Apis = ({UploadsApi uploads, LibraryToolsApi tools, LastfmApi lastfm});

typedef _Call = Future<Object?> Function(_Apis apis, Future<void>? abort);

const _item = '11111111-1111-4111-8111-111111111111';
const _batch = '22222222-2222-4222-8222-222222222222';
const _abcdefSha256 =
    'bef57ec7f53a6d40beb640a780a639c83bc29ac8a9816f1fc6c5c6dcd93c4721';

final Map<String, (_Way, _Call)> _lastfmCalls = {
  'status': (_Way.atOnce, (a, _) => a.lastfm.status()),
  'connect': (_Way.ownAction, (a, _) => a.lastfm.connect()),
  'complete': (_Way.ownAction, (a, _) => a.lastfm.complete()),
  'enable': (_Way.ownAction, (a, _) => a.lastfm.enable('c')),
  'disconnect': (_Way.ownAction, (a, _) => a.lastfm.disconnect()),
  'nowPlaying': (_Way.dropped, (a, _) => a.lastfm.nowPlaying(_item)),
};

final Map<String, (_Way, _Call)> _toolsCalls = {
  'preview': (
    _Way.untilVerified,
    (a, x) => a.tools.preview(const [], abortTrigger: x),
  ),
  'createJob': (
    _Way.untilVerified,
    (a, x) => a.tools.createJob('{}', abortTrigger: x),
  ),
  'getJob': (
    _Way.untilVerified,
    (a, x) => a.tools.getJob(_item, abortTrigger: x),
  ),
  'listJobs': (_Way.untilVerified, (a, x) => a.tools.listJobs(abortTrigger: x)),
  'listJobs for a page': (
    _Way.atOnce,
    (a, _) => a.tools.listJobs(waitForBinding: false),
  ),
  'listDuplicates': (
    _Way.untilVerified,
    (a, x) => a.tools.listDuplicates(abortTrigger: x),
  ),
  'listDuplicates for a page': (
    _Way.atOnce,
    (a, _) => a.tools.listDuplicates(waitForBinding: false),
  ),
  'duplicateSummary': (
    _Way.untilVerified,
    (a, x) => a.tools.duplicateSummary(abortTrigger: x),
  ),
  'duplicateSummary for a page': (
    _Way.atOnce,
    (a, _) => a.tools.duplicateSummary(waitForBinding: false),
  ),
  'dismissPair': (
    _Way.untilVerified,
    (a, x) => a.tools.dismissPair(_item, _batch, abortTrigger: x),
  ),
  'restorePair': (
    _Way.untilVerified,
    (a, x) => a.tools.restorePair(_item, _batch, abortTrigger: x),
  ),
};

final Map<String, (_Way, _Call)> _uploadsCalls = {
  'allocate': (
    _Way.untilVerified,
    (a, x) => a.uploads.allocate('{}', abortTrigger: x),
  ),
  'getItem': (
    _Way.untilVerified,
    (a, x) => a.uploads.getItem(_item, abortTrigger: x),
  ),
  'itemCover': (_Way.ownAction, (a, _) => a.uploads.itemCover(_item)),
  'getBatch': (
    _Way.untilVerified,
    (a, x) => a.uploads.getBatch(_batch, abortTrigger: x),
  ),
  'listBatches': (
    _Way.untilVerified,
    (a, x) => a.uploads.listBatches(abortTrigger: x),
  ),
  'listItems': (
    _Way.untilVerified,
    (a, x) => a.uploads.listItems(_batch, abortTrigger: x),
  ),
  'listItems for a page': (
    _Way.ownAction,
    (a, _) => a.uploads.listItems(_batch, wait: BindingWait.forPendingVerdict),
  ),
  'knownFiles': (
    _Way.atOnce,
    (a, _) => a.uploads.knownFiles([KnownFileQuery('a' * 64, 3)]),
  ),
  'cancelItem': (
    _Way.untilVerified,
    (a, x) => a.uploads.cancelItem(_item, abortTrigger: x),
  ),
  'usage': (_Way.untilVerified, (a, x) => a.uploads.usage(abortTrigger: x)),
  'commit': (
    _Way.untilVerified,
    (a, x) => a.uploads.commit(_item, '{}', abortTrigger: x),
  ),
  'resolveDuplicate': (
    _Way.untilVerified,
    (a, x) => a.uploads.resolveDuplicate(_item, '{}', abortTrigger: x),
  ),
  'retry': (
    _Way.untilVerified,
    (a, x) => a.uploads.retry(_item, expectedReviewVersion: 1, abortTrigger: x),
  ),
  'putContent': (
    _Way.untilVerified,
    (a, x) => a.uploads.putContent(
      _item,
      MemoryUploadSource(['abcdef'.codeUnits]),
      expectedLength: 6,
      expectedSha256: _abcdefSha256,
      abortTrigger: x,
    ),
  ),
};

/// The answer is the bound server's own and empty: what a call makes of it is
/// not asked here.
Future<(_Rig, SpyInnerClient, _Apis)> _apiRig() async {
  final rig = await _rig();
  final server = SpyInnerClient(
    headers: {
      'content-type': 'application/json',
      'x-server-instance-id': boundInstance,
    },
  );
  final api = testApiClient(
    'http://s',
    server,
  ).withInstanceCheck(ServerBindingRepository(rig.db).checkServedBy);
  return (
    rig,
    server,
    (
      uploads: UploadsApi(api: api, gate: rig.gate),
      tools: LibraryToolsApi(api: api, gate: rig.gate),
      lastfm: LastfmApi(api: api, gate: rig.gate),
    ),
  );
}

/// A check that runs, then a different server, then the bound one.
Future<void> _expectWaits(_Way way, _Call call) async {
  final (rig, server, apis) = await _apiRig();
  await rig.verify();
  final check = rig.startCheck();
  final out = _Outcome(call(apis, null));
  await pumpEventQueue();
  switch (way) {
    case _Way.atOnce:
      expect(out.error, _refused(BindingRefusal.notYet));
    case _Way.dropped:
      expect((out.done, out.error), (true, null));
    case _Way.ownAction || _Way.untilVerified:
      expect(out.done, isFalse, reason: 'it waits for the check');
  }
  expect(server.requests, isEmpty);

  await rig.answer(check, otherInstance);
  await pumpEventQueue();
  switch (way) {
    case _Way.ownAction:
      expect(out.error, _refused(BindingRefusal.differentServer));
    case _Way.untilVerified:
      expect(out.done, isFalse, reason: 'it waits for the bound server');
    case _Way.atOnce || _Way.dropped:
  }
  expect(server.requests, isEmpty);

  await rig.verify();
  if (way == _Way.untilVerified) await out.ended;
  await pumpEventQueue();
  expect(server.requests.length, way == _Way.untilVerified ? 1 : 0);
}

/// A verified server while offline, then the same server online again.
Future<void> _expectOffline(_Way way, _Call call) async {
  final (rig, server, apis) = await _apiRig();
  rig.offline = true;
  await rig.verify();
  final out = _Outcome(call(apis, null));
  switch (way) {
    case _Way.atOnce || _Way.ownAction:
      await pumpEventQueue();
      expect(out.error, _refused(BindingRefusal.notYet));
      expect(server.requests, isEmpty);
    case _Way.dropped || _Way.untilVerified:
      // No address rule: the token client decides at the send.
      await out.ended;
      expect(server.requests.length, 1);
  }

  rig.offline = false;
  final before = server.requests.length;
  await _Outcome(call(apis, null)).ended;
  expect(server.requests.length, before + 1);
}

Future<void> _expectAbortEndsWait(Matcher aborted, _Call call) async {
  final (rig, server, apis) = await _apiRig();
  final abort = Completer<void>();
  final out = _Outcome(call(apis, abort.future));
  await pumpEventQueue();
  expect(out.done, isFalse);

  abort.complete();
  await pumpEventQueue();
  expect(out.error, aborted);
  await rig.verify();
  await pumpEventQueue();
  expect(server.requests, isEmpty);
}

void _tableTests() {
  group('how each call waits', () {
    // Entries, not one merged map: two APIs may use the same name.
    final all = [
      ..._lastfmCalls.entries,
      ..._toolsCalls.entries,
      ..._uploadsCalls.entries,
    ];
    for (final MapEntry(key: name, value: (way, call)) in all) {
      test('$name: while the check runs and after its verdicts', () {
        return _expectWaits(way, call);
      });

      test('$name: on a verified server while offline', () {
        return _expectOffline(way, call);
      });
    }

    for (final (calls, aborted) in [
      (_toolsCalls, isA<LibraryToolsRequestAborted>()),
      (_uploadsCalls, isA<UploadTransferAborted>()),
    ]) {
      for (final MapEntry(key: name, value: (way, call)) in calls.entries) {
        if (way != _Way.untilVerified) continue;
        test('$name: its abort trigger ends the wait', () {
          return _expectAbortEndsWait(aborted, call);
        });
      }
    }
  });
}
