import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart' show Fake, fail;
import 'package:frontend/api/server_identity_api.dart';
import 'package:frontend/api/token_permit.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/history_intent.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:http/http.dart' as http;
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The signed-in user of test sessions: `testCredentials.userId`. Seeded
/// rows and test gates use it, so the gate's local user check
/// passes as in a real signed-in session.
const testUserId = 1;

/// The bound server of test sessions: the instance id [seedTestBinding]
/// stores and [autoVerifiedGateOverride] answers by default.
const testInstanceId = 'inst-1';

/// The answer of the bound server itself that it does not have a track.
http.Response trackNotFound({int status = 404}) => http.Response(
  '{"detail":"Track not found"}',
  status,
  headers: const {
    'content-type': 'application/json',
    'x-server-instance-id': testInstanceId,
  },
);

extension TestBinding on ServerBindingRepository {
  /// The binding of [testUserId] to the server [testInstanceId].
  Future<ServerBindingRecord> bind(String baseUrl) =>
      ensureBinding(baseUrl, userId: testUserId, instanceId: testInstanceId);
}

/// A live session's binding row. Every fenced writer (catalog sync,
/// edit outbox, queue writes) is a no-op without one, exactly as after a
/// reset, so tests that exercise those writers outside the real session flow
/// seed it first. Returns the binding token. With [reconciled] the row also
/// carries `catalog_reconciled_at_binding` (readiness), as after the
/// first full catalog sync.
Future<String> seedTestBinding(
  AppDatabase db, {
  String baseUrl = 'http://test',
  String instanceId = testInstanceId,
  int userId = testUserId,
  bool reconciled = false,
}) async {
  final repo = ServerBindingRepository(db);
  final binding = await repo.ensureBinding(
    baseUrl,
    userId: userId,
    instanceId: instanceId,
  );
  if (reconciled) {
    await repo.runFenced(
      binding.localBindingId,
      repo.markCatalogReconciledInTransaction,
    );
  }
  return binding.localBindingId;
}

/// A complete sync of the library ends well, and [container] keeps its time.
Future<void> endLibrarySync(ProviderContainer container) => container
    .read(lastSyncsProvider.notifier)
    .start(SyncJob.library)
    .endedWell();

/// A device signed in to the bound server on which a complete library sync
/// has ended. It replaces the preferences.
Future<void> seedCompleteSync(AppDatabase db) async {
  await seedTestBinding(db, reconciled: true);
  SharedPreferences.setMockInitialValues({});
  final container = ProviderContainer();
  await endLibrarySync(container);
  container.dispose();
}

/// A click on the album [albumId] of a session that [seedTestBinding] has
/// bound and reconciled.
HistoryIntent albumIntentOf(int albumId) => HistoryIntent.forScope(
  AlbumScope(artistId: 1, albumId: albumId),
  const ServerBindingRecord(
    instanceId: testInstanceId,
    localBindingId: 'token',
    lastBaseUrl: 'http://test',
    boundAtMs: 0,
    catalogReconciled: true,
    userId: testUserId,
  ),
)!;

/// One probe the gate asked a [ControlledGate] for, held until the test
/// answers it.
class ProbeTicket {
  ProbeTicket._(this._owner, this.sequence, this.url, this.reportOffline);

  final ControlledGate _owner;
  final _answer = Completer<ServerIdentity>();

  /// 1 for the gate's first probe, then one more per probe.
  final int sequence;

  /// The base URL the probe was asked to read.
  final String url;

  /// The probe's `reportOffline` flag.
  final bool reportOffline;

  /// Answers this probe with the server's [instanceId].
  void respond(String? instanceId) {
    _owner._take(this);
    _answer.complete(ServerIdentity(instanceId));
  }

  /// Fails this probe with [error].
  void fail(Object error) {
    _owner._take(this);
    _answer.completeError(error);
  }
}

class _ProbeWaiter {
  _ProbeWaiter(this.after, this.url);
  final int after;
  final String url;
  final found = Completer<ProbeTicket>();
  bool matches(ProbeTicket t) => t.sequence > after && t.url == url;
}

/// A binding gate whose probe the test controls; [respond] completes the
/// oldest pending probe, [nextProbe] hands out one probe to answer.
///
/// The gate's own timers (a failed check's retry, the wait bound) never fire
/// by default. [timer] replaces that: [boundOnlyGateTimer] lets the wait
/// bound run on the test's (fake) time.
class ControlledGate {
  ControlledGate(
    AppDatabase db, {
    int? signedInUserId = testUserId,
    Timer Function(Duration, void Function())? timer,
  }) {
    gate = ServerBindingGate(
      repository: ServerBindingRepository(db),
      signedInUserId: signedInUserId,
      probe: _probe,
      backoff: BackoffSchedule(jitter: 0),
      timer: timer ?? (d, f) => Timer(const Duration(days: 1), f),
    );
  }

  final _pending = <ProbeTicket>[];
  final _waiters = <_ProbeWaiter>[];
  late final ServerBindingGate gate;

  /// The `reportOffline` flag of each probe, in order.
  final reportOfflineFlags = <bool>[];

  /// The base URL each probe was asked to read, in order.
  final probedUrls = <String>[];

  /// How many probes the gate has asked for so far: the [ProbeTicket.sequence]
  /// of the latest one. Read it before starting a connection and pass it to
  /// [nextProbe] as `after`.
  int get probeSequence => probedUrls.length;

  Future<ServerIdentity> _probe({
    required String baseUrl,
    required bool reportOffline,
  }) {
    probedUrls.add(baseUrl);
    reportOfflineFlags.add(reportOffline);
    final ticket = ProbeTicket._(
      this,
      probedUrls.length,
      baseUrl,
      reportOffline,
    );
    _pending.add(ticket);
    for (final w in [..._waiters]) {
      if (w.matches(ticket)) {
        _waiters.remove(w);
        w.found.complete(ticket);
      }
    }
    return ticket._answer.future;
  }

  void _take(ProbeTicket ticket) {
    if (!_pending.remove(ticket)) {
      throw StateError('probe ${ticket.sequence} was already answered');
    }
  }

  _ProbeWaiter _wait(int after, String url) {
    final w = _ProbeWaiter(after, url);
    for (final t in _pending) {
      if (w.matches(t)) {
        w.found.complete(t);
        return w;
      }
    }
    _waiters.add(w);
    return w;
  }

  /// The first unanswered probe for [url] the gate asked for after the
  /// [probeSequence] value [after]: one already queued, or the next to come.
  Future<ProbeTicket> nextProbe({required int after, required String url}) =>
      _wait(after, url).found.future;

  int get pendingProbes => _pending.length;

  void respond(String? instanceId) => _pending.first.respond(instanceId);

  void fail(Object error) => _pending.first.fail(error);

  /// Disposes the gate first, so a probe released now is dropped as stale,
  /// then releases every held probe and forgets every waiter.
  void dispose() {
    gate.dispose();
    for (final t in [..._pending]) {
      t.fail(StateError('the test gate was disposed'));
    }
    _waiters.clear();
  }
}

/// Runs one connection of [g]'s gate to [url] and answers exactly its probe
/// with [instanceId], then waits for that attempt to finish. Fails the test
/// with the observed verdict when the attempt ends without probing [url].
Future<void> verifyGate(
  ControlledGate g, {
  required String url,
  required String instanceId,
  bool reportOffline = true,
}) async {
  final after = g.probeSequence;
  final attempt = g.gate.startConnection(url, reportOffline: reportOffline);
  final waiter = g._wait(after, url);
  final ticket = await Future.any<ProbeTicket?>([
    waiter.found.future,
    attempt.then((_) => null),
  ]);
  if (ticket == null) {
    g._waiters.remove(waiter);
    fail('the connection to $url ended without a probe: ${g.gate.state}');
  }
  if (ticket.reportOffline != reportOffline) {
    fail('the probe of $url carried reportOffline ${ticket.reportOffline}');
  }
  ticket.respond(instanceId);
  await attempt;
}

/// A token permit with a fixed answer and no verdict pending.
class FixedPermit implements TokenPermit {
  const FixedPermit({this.allow = true});
  final bool allow;
  @override
  bool allowsTokenTo(Uri url) => allow;
  @override
  Future<void> verdictSettled() => Future.value();
}

/// A token permit with no verdict pending, whose answer the test changes.
class SettablePermit implements TokenPermit {
  SettablePermit({required this.allow});
  bool allow;
  @override
  bool allowsTokenTo(Uri url) => allow;
  @override
  Future<void> verdictSettled() => Future.value();
}

/// A binding gate that stands at [state] for good and answers every token
/// question with [allowsToken]; a token is allowed only by a verified state,
/// which carries it. Every other member throws.
class FixedGate extends Fake implements ServerBindingGate {
  FixedGate(this.state, {this.allowsToken = false}) {
    if (allowsToken && state is! BindingVerified) {
      throw ArgumentError('a token is allowed only by a verified state');
    }
  }

  @override
  final BindingGateState state;
  final bool allowsToken;

  /// The URLs the token questions were asked about, in order.
  final asked = <String>[];

  @override
  bool get lastVerdictFailed => state is BindingUnverified;

  @override
  bool get isVerifiedNow => state is BindingVerified;

  @override
  Future<String> awaitVerified() => switch (state) {
    BindingVerified(:final token) => Future.value(token),
    _ => throw UnimplementedError('awaitVerified of an unverified FixedGate'),
  };

  @override
  bool allowsTokenTo(Uri url) {
    asked.add('$url');
    return allowsToken;
  }

  @override
  bool maySendTokenTo(String baseUrl) {
    asked.add(baseUrl);
    return allowsToken;
  }

  @override
  Future<bool> whenMaySendTokenTo(String baseUrl) async {
    asked.add(baseUrl);
    return allowsToken;
  }

  @override
  Future<void> verdictSettled() => Future.value();
}

/// A binding repository whose fence fails, as a disk error would.
class FailingFenceRepository extends ServerBindingRepository {
  FailingFenceRepository(super.db, {Object? error})
    : error = error ?? StateError('disk I/O error');
  final Object error;
  @override
  Future<void> fence() async =>
      Error.throwWithStackTrace(error, StackTrace.current);
}

/// A gate timer for fake-time tests of the wait bound
/// ([ServerBindingGate.tokenWaitBound]): the bound runs as asked; every other
/// gate timer (a failed check's retry) never fires.
Timer boundOnlyGateTimer(Duration delay, void Function() fire) => Timer(
  delay == ServerBindingGate.tokenWaitBound ? delay : const Duration(days: 1),
  fire,
);

/// Overrides the scope's binding gate with one whose probe answers
/// [instanceId] immediately. With [startOnRead] it also starts a connection
/// when first read, for tests whose subject is not the gate but which run
/// gated work (catalog sync, recovery); then the scope's binding row must
/// already exist (see [seedTestBinding]). Session tests pass false: the
/// session starts its own connections.
Override autoVerifiedGateOverride({
  String baseUrl = 'http://test',
  String instanceId = testInstanceId,
  bool startOnRead = true,
}) => serverBindingGateProvider.overrideWith((ref) {
  final gate = ServerBindingGate(
    repository: ref.read(serverBindingRepositoryProvider),
    signedInUserId: testUserId,
    probe: ({required String baseUrl, required bool reportOffline}) async =>
        ServerIdentity(instanceId),
    backoff: BackoffSchedule(jitter: 0),
  );
  if (startOnRead) unawaited(gate.startConnection(baseUrl));
  ref.onDispose(gate.dispose);
  return gate;
});
