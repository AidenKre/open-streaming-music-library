import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/uploads/upload_import_sync.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';

import '../../helpers/test_offline.dart';

/// Records every trigger it recovers for, in order. Used to assert the
/// priority-sorted, trigger-filtered invocation contract.
class _Recording implements RecoverableService {
  @override
  bool get requiresBinding => false; // local: never awaits the gate

  _Recording(this.label, this.priority, this.triggers, this.log);

  final String label;
  final int priority;
  @override
  final Set<RecoveryTrigger> triggers;
  final List<String> log;

  @override
  int get recoveryPriority => priority;

  @override
  Future<void> recover(RecoveryTrigger trigger) async {
    log.add(label);
  }
}

/// A gate that only answers whether it is verified now.
class _Gate extends Fake implements ServerBindingGate {
  bool verified = true;
  @override
  bool get isVerifiedNow => verified;
}

/// Records what a recovery adapter asks of its subsystem.
class _Uploads extends Fake implements UploadManager {
  final log = <String>[];
  @override
  void resumeAfterBoundServerBack() => log.add('resume');
  @override
  void request(String reason, {bool bypassBackoff = false}) =>
      log.add('request $reason');
}

/// Counts how often a verified connection asks for an owed library sync.
class _ImportSync extends Fake implements UploadImportSync {
  int asks = 0;
  @override
  void askIfOwed() => asks++;
}

class _Deletions extends Fake implements DeleteJobsManager {
  final log = <String>[];
  @override
  void resumeAfterBoundServerBack() => log.add('resume');
  @override
  void request(String reason, {bool bypassBackoff = false}) =>
      log.add('request $reason');
}

class _Downloads extends Fake implements DownloadManager {
  final log = <String>[];
  @override
  void resumeAfterBoundServerBack() => log.add('resume');
  @override
  void resumeIfPaused() => log.add('resumeIfPaused');
}

/// Throws on recover to verify per-member try/catch isolation.
class _Throwing implements RecoverableService {
  @override
  bool get requiresBinding => false; // local: never awaits the gate

  _Throwing(this.priority, this.triggers, this.log);

  final int priority;
  @override
  final Set<RecoveryTrigger> triggers;
  final List<String> log;

  @override
  int get recoveryPriority => priority;

  @override
  Future<void> recover(RecoveryTrigger trigger) async {
    log.add('threw');
    throw StateError('boom');
  }
}

/// Blocks inside [recover] until [release] is completed, so a test can hold a
/// run open and fire a second [RecoveryService.runFor] against it.
class _Blocking implements RecoverableService {
  @override
  bool get requiresBinding => false; // local: never awaits the gate

  _Blocking(this.triggers, this.log);

  @override
  final Set<RecoveryTrigger> triggers;
  final List<String> log;
  final Completer<void> release = Completer<void>();

  /// Completed the first time [recover] is entered, before it waits.
  final Completer<void> entered = Completer<void>();
  int calls = 0;

  @override
  int get recoveryPriority => 0;

  @override
  Future<void> recover(RecoveryTrigger trigger) async {
    calls++;
    log.add('start');
    if (!entered.isCompleted) entered.complete();
    await release.future;
    log.add('end');
  }

  /// Lets a held run finish, so a failed case cannot strand teardown.
  void releaseIfHeld() {
    if (!release.isCompleted) release.complete();
  }
}

/// Bounds a wait on an entry signal; it only fires when the entry never
/// comes, which fails the case instead of hanging it.
const _entryBound = Duration(seconds: 5);

ProviderContainer _containerWith(List<RecoverableService> registry) {
  final container = ProviderContainer(
    overrides: [recoverablesProvider.overrideWithValue(registry)],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  group('RecoveryService trigger filtering + ordering', () {
    test(
      'runs only members registered for the trigger, in descending priority',
      () async {
        final log = <String>[];
        final container = _containerWith([
          _Recording('sync', RecoveryPriority.sync, const {
            RecoveryTrigger.networkRecovered,
          }, log),
          _Recording('resume', RecoveryPriority.resumeDownloads, const {
            RecoveryTrigger.networkRecovered,
          }, log),
          // Different trigger — must be skipped on networkRecovered.
          _Recording('reconcile', RecoveryPriority.reconcileDownloads, const {
            RecoveryTrigger.coldStart,
            RecoveryTrigger.appResume,
          }, log),
        ]);

        await container
            .read(recoveryServiceProvider)
            .runFor(RecoveryTrigger.networkRecovered);

        // sync (100) before resume (80); reconcile excluded.
        expect(log, ['sync', 'resume']);
      },
    );

    test('priority sort is independent of registration order', () async {
      final log = <String>[];
      const t = {RecoveryTrigger.networkRecovered};
      final container = _containerWith([
        _Recording('low', 10, t, log),
        _Recording('high', 100, t, log),
        _Recording('mid', 50, t, log),
      ]);

      await container
          .read(recoveryServiceProvider)
          .runFor(RecoveryTrigger.networkRecovered);

      expect(log, ['high', 'mid', 'low']);
    });

    test('a member firing on multiple triggers runs on each', () async {
      final log = <String>[];
      final container = _containerWith([
        _Recording('reconcile', RecoveryPriority.reconcileDownloads, const {
          RecoveryTrigger.coldStart,
          RecoveryTrigger.appResume,
        }, log),
      ]);
      final service = container.read(recoveryServiceProvider);

      await service.runFor(RecoveryTrigger.coldStart);
      await service.runFor(RecoveryTrigger.appResume);
      // Not registered for networkRecovered — no-op.
      await service.runFor(RecoveryTrigger.networkRecovered);

      expect(log, ['reconcile', 'reconcile']);
    });
  });

  group('RecoveryService failure isolation', () {
    test(
      'a throwing member does not abort the rest and never throws',
      () async {
        final log = <String>[];
        const t = {RecoveryTrigger.networkRecovered};
        final container = _containerWith([
          _Recording('first', 100, t, log),
          _Throwing(50, t, log),
          _Recording('last', 10, t, log),
        ]);

        // Must complete normally — recovery is fire-and-forget and never
        // surfaces failure to the caller.
        await expectLater(
          container
              .read(recoveryServiceProvider)
              .runFor(RecoveryTrigger.networkRecovered),
          completes,
        );

        expect(log, ['first', 'threw', 'last']);
      },
    );
  });

  group('RecoveryService per-trigger re-entrancy', () {
    test('a second run for an in-flight trigger dedupes onto it', () async {
      final log = <String>[];
      final blocking = _Blocking(const {RecoveryTrigger.networkRecovered}, log);
      final container = _containerWith([blocking]);
      final service = container.read(recoveryServiceProvider);

      final first = service.runFor(RecoveryTrigger.networkRecovered);
      try {
        // The first run is inside its member before the flap arrives.
        await blocking.entered.future.timeout(_entryBound);
        final second = service.runFor(RecoveryTrigger.networkRecovered);

        // Same in-flight run handed back — the flap did not start a 2nd pass.
        expect(identical(first, second), isTrue);

        blocking.release.complete();
        await Future.wait([first, second]);

        expect(blocking.calls, 1);
        expect(log, ['start', 'end']);

        // After completion the guard must clear: a later edge on the SAME
        // service re-runs the body. `release` is already completed, so this
        // run finishes immediately and bumps `calls` to 2. If
        // `_inFlight.remove` were dropped, this `runFor` would dedupe onto the
        // finished first run and `calls` would stay 1 — so this asserts the
        // entry was cleared.
        final third = service.runFor(RecoveryTrigger.networkRecovered);
        expect(identical(third, first), isFalse);
        await third;
        expect(blocking.calls, 2);
      } finally {
        blocking.releaseIfHeld();
      }
    });

    test(
      'different triggers run concurrently, not blocked by each other',
      () async {
        final log = <String>[];
        final coldBlocking = _Blocking(const {RecoveryTrigger.coldStart}, log);
        final netBlocking = _Blocking(const {
          RecoveryTrigger.networkRecovered,
        }, log);
        final container = _containerWith([coldBlocking, netBlocking]);
        final service = container.read(recoveryServiceProvider);

        final cold = service.runFor(RecoveryTrigger.coldStart);
        final net = service.runFor(RecoveryTrigger.networkRecovered);
        try {
          // Both bodies entered before either released — distinct triggers do
          // not serialize against one another.
          await Future.wait([
            coldBlocking.entered.future,
            netBlocking.entered.future,
          ]).timeout(_entryBound);
          expect(coldBlocking.calls, 1);
          expect(netBlocking.calls, 1);

          coldBlocking.release.complete();
          netBlocking.release.complete();
          await Future.wait([cold, net]);
        } finally {
          coldBlocking.releaseIfHeld();
          netBlocking.releaseIfHeld();
        }
      },
    );
  });

  group('recoverablesProvider default registration', () {
    test('advertises sync, app-info, history, resume-downloads, '
        'resume-conversions, and reconcile adapters', () {
      // No member overrides — exercises the real default list. The adapters
      // are private, so assert by count + trigger coverage rather than type.
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final registered = container.read(recoverablesProvider);
      expect(registered, hasLength(9));

      final networkMembers = registered
          .where((r) => r.triggers.contains(RecoveryTrigger.networkRecovered))
          .toList();
      expect(
        networkMembers,
        hasLength(7),
        reason:
            'sync + app-info + history + uploads + delete-jobs + '
            'resume-downloads + resume-conversions fire on network '
            'recovery',
      );

      final coldMembers = registered
          .where((r) => r.triggers.contains(RecoveryTrigger.coldStart))
          .toList();
      expect(
        coldMembers,
        hasLength(6),
        reason:
            'reconcile + resume-conversions + history + uploads + '
            'delete-jobs + owned-file cleanup fire on cold start',
      );

      final conversionMembers = registered
          .where(
            (r) => r.recoveryPriority == RecoveryPriority.resumeConversions,
          )
          .toList();
      expect(conversionMembers, hasLength(1));
      expect(
        conversionMembers.single.triggers,
        containsAll(<RecoveryTrigger>{
          RecoveryTrigger.networkRecovered,
          RecoveryTrigger.coldStart,
          RecoveryTrigger.appResume,
        }),
        reason:
            'conversion polling restarts on reconnect and catches up '
            'on cold start and resume',
      );

      final reconcileMembers = coldMembers
          .where(
            (r) => r.recoveryPriority == RecoveryPriority.reconcileDownloads,
          )
          .toList();
      expect(reconcileMembers, hasLength(1));
      expect(
        reconcileMembers.single.triggers,
        contains(RecoveryTrigger.appResume),
        reason: 'reconcile also fires on resume',
      );
    });

    // The bound server is verified again after a different-server block:
    // the four runners a 401 from the other server can park resume.
    test('the bound server back resumes downloads, history, uploads and '
        'deletions', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final members = container
          .read(recoverablesProvider)
          .where((r) => r.triggers.contains(RecoveryTrigger.boundServerBack))
          .map((r) => r.recoveryPriority)
          .toSet();
      expect(members, {
        RecoveryPriority.appInfo,
        RecoveryPriority.resumeDownloads,
        RecoveryPriority.history,
        RecoveryPriority.uploads,
        RecoveryPriority.deleteJobs,
      });
    });

    test('the bound server back reopens a history runner a 401 parked, and '
        'its pass runs', () async {
      final passes = <Set<String>>[];
      PassOutcome outcome = const PassParked();
      final runner = SingleFlightRunner(
        name: 'history',
        backoff: BackoffSchedule(jitter: 0),
        pass: (reasons) async {
          passes.add({...reasons});
          return outcome;
        },
      );
      addTearDown(runner.quiesce);
      final gate = _Gate();
      final container = ProviderContainer(
        overrides: [
          historyRunnerProvider.overrideWithValue(runner),
          serverBindingGateProvider.overrideWithValue(gate),
        ],
      );
      addTearDown(container.dispose);
      runner.request('timer');
      await runner.whenIdle();
      expect(passes, hasLength(1)); // parked by the 401

      outcome = const PassDone();
      final history = container
          .read(recoverablesProvider)
          .singleWhere((r) => r.recoveryPriority == RecoveryPriority.history);
      await history.recover(RecoveryTrigger.networkRecovered);
      await runner.whenIdle();
      expect(passes, hasLength(1), reason: 'an ordinary edge does not reopen');

      gate.verified = false; // signed out before this member's turn
      await history.recover(RecoveryTrigger.boundServerBack);
      await runner.whenIdle();
      expect(passes, hasLength(1), reason: 'not verified: stays parked');

      gate.verified = true;
      await history.recover(RecoveryTrigger.boundServerBack);
      await runner.whenIdle();
      expect(passes, hasLength(2));
      expect(passes.last, {'boundServerBack'});
    });

    group('the bound server back: each adapter resumes its subsystem only '
        'then, and only while the server is verified', () {
      late _Gate gate;
      late _Uploads uploads;
      late _ImportSync importSync;
      late _Deletions deletions;
      late _Downloads downloads;
      late ProviderContainer container;

      setUp(() {
        gate = _Gate();
        uploads = _Uploads();
        importSync = _ImportSync();
        deletions = _Deletions();
        downloads = _Downloads();
        container = ProviderContainer(
          overrides: [
            serverBindingGateProvider.overrideWithValue(gate),
            uploadManagerProvider.overrideWithValue(uploads),
            uploadImportSyncProvider.overrideWithValue(importSync),
            deleteJobsManagerProvider.overrideWithValue(deletions),
            downloadManagerProvider.overrideWithValue(downloads),
          ],
        );
      });
      tearDown(() => container.dispose());

      RecoverableService member(int priority) => container
          .read(recoverablesProvider)
          .singleWhere((r) => r.recoveryPriority == priority);

      test('uploads', () async {
        final m = member(RecoveryPriority.uploads);
        await m.recover(RecoveryTrigger.networkRecovered);
        await m.recover(RecoveryTrigger.boundServerBack);
        gate.verified = false; // signed out meanwhile
        await m.recover(RecoveryTrigger.boundServerBack);
        expect(uploads.log, [
          'request networkRecovered',
          'resume',
          'request boundServerBack',
          'request boundServerBack',
        ]);
        expect(importSync.asks, 1, reason: 'a verified bound server only');
      });

      test('deletions', () async {
        final m = member(RecoveryPriority.deleteJobs);
        await m.recover(RecoveryTrigger.networkRecovered);
        await m.recover(RecoveryTrigger.boundServerBack);
        gate.verified = false;
        await m.recover(RecoveryTrigger.boundServerBack);
        expect(deletions.log, [
          'request networkRecovered',
          'resume',
          'request boundServerBack',
          'request boundServerBack',
        ]);
      });

      test('downloads', () async {
        final m = member(RecoveryPriority.resumeDownloads);
        await m.recover(RecoveryTrigger.networkRecovered);
        await m.recover(RecoveryTrigger.boundServerBack);
        gate.verified = false;
        await m.recover(RecoveryTrigger.boundServerBack);
        expect(downloads.log, ['resumeIfPaused', 'resume', 'resumeIfPaused']);
      });
    });

    test('network recovery re-fetches app capabilities', () async {
      // After an offline cold start appInfoProvider holds the cached/default
      // capabilities (no `convert` action); it must reload once the server is
      // reachable or the Convert entry stays hidden all session.
      var loads = 0;
      final container = ProviderContainer(
        overrides: [
          appInfoProvider.overrideWith((ref) async {
            loads++;
            return defaultAppInfo();
          }),
        ],
      );
      addTearDown(container.dispose);
      await container.read(appInfoProvider.future);
      expect(loads, 1);

      final member = container
          .read(recoverablesProvider)
          .where((r) => r.recoveryPriority == RecoveryPriority.appInfo)
          .single;
      expect(member.triggers, {
        RecoveryTrigger.networkRecovered,
        RecoveryTrigger.appResume,
        RecoveryTrigger.boundServerBack,
      });

      await member.recover(RecoveryTrigger.networkRecovered);
      expect(loads, 2, reason: 'invalidated and re-loaded');
    });

    // One failed /app/info read while online leaves the cached blob, and
    // a cached block never starts a request: without a re-read on resume,
    // deletions and Last.fm stay off until a restart or an offline flap.
    test(
      'appResume re-reads a cached app info while online, not a live one',
      () async {
        var loads = 0;
        var answerLive = false;
        final container = ProviderContainer(
          overrides: [
            offlineModeProvider.overrideWith(() => TestOffline(false)),
            appInfoProvider.overrideWith((ref) async {
              loads++;
              return answerLive
                  ? defaultAppInfo()
                  : defaultAppInfo().asCached();
            }),
          ],
        );
        addTearDown(container.dispose);
        await container.read(appInfoProvider.future);
        expect(loads, 1);

        final member = container
            .read(recoverablesProvider)
            .singleWhere((r) => r.recoveryPriority == RecoveryPriority.appInfo);

        answerLive = true;
        await member.recover(RecoveryTrigger.appResume);
        expect(loads, 2, reason: 'the cached blob is read again');
        expect((await container.read(appInfoProvider.future)).fromCache, false);

        await member.recover(RecoveryTrigger.appResume);
        await member.recover(RecoveryTrigger.boundServerBack);
        expect(loads, 2, reason: 'a live blob is not read again');
      },
    );

    test(
      'appResume does not re-read a cached app info while offline',
      () async {
        var loads = 0;
        final container = ProviderContainer(
          overrides: [
            offlineModeProvider.overrideWith(() => TestOffline(true)),
            appInfoProvider.overrideWith((ref) async {
              loads++;
              return defaultAppInfo().asCached();
            }),
          ],
        );
        addTearDown(container.dispose);
        await container.read(appInfoProvider.future);

        await container
            .read(recoverablesProvider)
            .singleWhere((r) => r.recoveryPriority == RecoveryPriority.appInfo)
            .recover(RecoveryTrigger.appResume);
        expect(loads, 1);
      },
    );

    test('sync also fires on app resume', () {
      // A server-side change made while the app was backgrounded is only
      // caught up by a `/changes` pull, so sync runs on resume too, not only
      // on `networkRecovered`; otherwise stale local state stays on screen
      // until some page starts a sync.
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final syncMembers = container
          .read(recoverablesProvider)
          .where((r) => r.triggers.contains(RecoveryTrigger.networkRecovered))
          .where((r) => r.recoveryPriority == RecoveryPriority.sync)
          .toList();
      expect(syncMembers, hasLength(1), reason: 'the sync adapter exists');
      expect(
        syncMembers.single.triggers,
        contains(RecoveryTrigger.appResume),
        reason:
            'sync only runs on networkRecovered — resuming the app from '
            'the background never re-pulls `/changes`, so server-side '
            'changes (like an artist rename that orphans a local card) '
            'are not reconciled just by foregrounding the app',
      );
    });
  });
}
