// The owed library sync: a sync that did not run (false, or past its five
// tries) stays owed and is asked for again at the next verified connection, and
// while imports land a sync is asked for at most once a minute. Built on the
// import sync's runner.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/uploads/upload_import_sync.dart';
import 'package:frontend/services/uploads/upload_manager.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/upload_manager_harness.dart';

/// The grouped counts the sync is fed: the number of items in each state.
Map<UploadItemState, int> _counts(Map<String, String> states) {
  final counts = <UploadItemState, int>{};
  for (final state in states.values.map(UploadItemState.of)) {
    counts[state] = (counts[state] ?? 0) + 1;
  }
  return counts;
}

void main() {
  late int syncs;
  late bool ran;
  late ManualTimers timers;
  late FakeClock clock;

  UploadImportSync build({Duration minGap = Duration.zero}) => UploadImportSync(
    () async {
      syncs++;
      return ran;
    },
    timer: timers.call,
    backoff: BackoffSchedule(jitter: 0),
    clock: clock,
    minGap: minGap,
  );

  var n = 0;
  void anImport(UploadImportSync sync) {
    final uuid = 'x-${n++}';
    sync.onStateCounts(_counts({uuid: 'committing'}));
    sync.onStateCounts(_counts({uuid: 'imported'}));
  }

  /// Fires the retry timers until none is left.
  Future<void> retriesRunOut() async {
    while (timers.active.isNotEmpty) {
      timers.fire();
      await pumpEventQueue();
    }
  }

  setUp(() {
    syncs = 0;
    ran = true;
    timers = ManualTimers();
    clock = FakeClock(startUtcMs: 1000000);
  });

  test('a sync that ran leaves nothing owed', () async {
    final sync = build();
    addTearDown(sync.close);
    anImport(sync);
    await pumpEventQueue();
    expect(syncs, 1);
    expect(sync.owed, isFalse);
    sync.askIfOwed();
    await pumpEventQueue();
    expect(syncs, 1);
  });

  test('past its five tries the sync stays owed; a verified connection asks '
      'for one more', () async {
    final sync = build();
    addTearDown(sync.close);
    ran = false;
    anImport(sync);
    await pumpEventQueue();
    await retriesRunOut();
    expect(syncs, 1 + UploadImportSync.retryLimit);
    expect(sync.owed, isTrue);

    ran = true;
    sync.askIfOwed();
    await pumpEventQueue();
    expect(syncs, 2 + UploadImportSync.retryLimit);
    expect(sync.owed, isFalse);

    sync.askIfOwed();
    await pumpEventQueue();
    expect(syncs, 2 + UploadImportSync.retryLimit, reason: 'no longer owed');
  });

  test('a verified connection while the retries still run counts them '
      'anew', () async {
    final sync = build();
    addTearDown(sync.close);
    ran = false;
    anImport(sync);
    await pumpEventQueue();
    for (var i = 0; i < UploadImportSync.retryLimit - 1; i++) {
      timers.fire();
      await pumpEventQueue();
    }
    expect(syncs, UploadImportSync.retryLimit, reason: 'four retries fired');
    final before = syncs;

    sync.askIfOwed();
    await pumpEventQueue();
    await retriesRunOut();
    expect(
      syncs - before,
      1 + UploadImportSync.retryLimit,
      reason: 'the asked sync and a whole new ladder of retries',
    );
    expect(sync.owed, isTrue);
  });

  test('an import that lands while a sync runs stays owed after it, and '
      'another sync follows', () async {
    final gates = <Completer<bool>>[];
    final sync = UploadImportSync(
      () {
        syncs++;
        final gate = Completer<bool>();
        gates.add(gate);
        return gate.future;
      },
      timer: timers.call,
      backoff: BackoffSchedule(jitter: 0),
      clock: clock,
    );
    addTearDown(sync.close);

    anImport(sync);
    await pumpEventQueue();
    expect(syncs, 1, reason: 'the first sync is held inside its call');

    anImport(sync);
    await pumpEventQueue();
    expect(syncs, 1, reason: 'one sync runs at a time');

    gates[0].complete(true);
    await pumpEventQueue();
    expect(sync.owed, isTrue, reason: 'the second import was not in that sync');
    expect(syncs, 2, reason: 'another sync is requested');

    gates[1].complete(true);
    await pumpEventQueue();
    expect(sync.owed, isFalse, reason: 'no import landed during the last one');
    expect(syncs, 2);
  });

  test(
    'the gap timer asks for nothing when an owed ask already synced',
    () async {
      final sync = build(minGap: UploadImportSync.syncGap);
      addTearDown(sync.close);
      anImport(sync);
      await pumpEventQueue();
      expect(syncs, 1);

      // An import inside the minute arms the timer; a sync that is asked for
      // by hand (a verified connection) brings that import's tracks.
      clock.advance(const Duration(seconds: 20));
      anImport(sync);
      await pumpEventQueue();
      expect(sync.owed, isTrue);
      expect(timers.active, hasLength(1));
      sync.askIfOwed();
      await pumpEventQueue();
      expect(syncs, 2);
      expect(sync.owed, isFalse);

      clock.advance(const Duration(seconds: 60));
      timers.fire();
      await pumpEventQueue();
      expect(syncs, 2, reason: 'nothing is owed: the timer asks for nothing');
    },
  );

  test('imports every 5 s for 3 minutes ask for at most 3 syncs', () async {
    final sync = build(minGap: UploadImportSync.syncGap);
    addTearDown(sync.close);
    final start = clock.nowUtcMs();
    for (var t = 0; t < 180; t += 5) {
      anImport(sync);
      await pumpEventQueue();
      clock.advance(const Duration(seconds: 5));
      // The timer that waits for the minute to pass fires when it is up;
      // the last 5 s are the end of the 3 minutes.
      final due = clock.nowUtcMs() - start >= (t ~/ 60 + 1) * 60000;
      if (due && t + 5 < 180) timers.fire();
      await pumpEventQueue();
    }
    expect(syncs, 3);
    expect(sync.owed, isTrue, reason: 'the imports of the last minute wait');
  });

  test(
    'imports inside the minute wait for it, then one sync follows',
    () async {
      final sync = build(minGap: UploadImportSync.syncGap);
      addTearDown(sync.close);
      anImport(sync);
      await pumpEventQueue();
      expect(syncs, 1);

      clock.advance(const Duration(seconds: 20));
      anImport(sync);
      anImport(sync);
      await pumpEventQueue();
      expect(syncs, 1);
      expect(sync.owed, isTrue);
      expect(
        [for (final t in timers.active) t.duration],
        [const Duration(seconds: 40)],
      );

      clock.advance(const Duration(seconds: 40));
      timers.fire();
      await pumpEventQueue();
      expect(syncs, 2);
      expect(sync.owed, isFalse);
    },
  );

  // The resume path: the manager was quiesced while a sync was owed, a new
  // manager is built over a verified connection, and the recovery edge of
  // the bound server being back asks for the sync.
  test('the manager is quiesced with a sync owed and rebuilt over a '
      'verified connection: the sync is asked for', () async {
    final sync = build();
    addTearDown(sync.close);
    ran = false;
    anImport(sync);
    await pumpEventQueue();
    await retriesRunOut();
    expect(sync.owed, isTrue);
    final before = syncs;

    final h = await UploadHarness.create();
    addTearDown(h.dispose);
    await h.manager.quiesce();
    h.manager = h.build();
    await h.verify();
    final gate = FixedGate(
      const BindingVerified(token: 'bind', instanceId: testInstanceId),
    );
    final container = ProviderContainer(
      overrides: [
        serverBindingGateProvider.overrideWithValue(gate),
        uploadManagerProvider.overrideWithValue(h.manager),
        uploadImportSyncProvider.overrideWithValue(sync),
      ],
    );
    addTearDown(container.dispose);
    final uploads = container
        .read(recoverablesProvider)
        .singleWhere((r) => r.recoveryPriority == RecoveryPriority.uploads);

    ran = true;
    await uploads.recover(RecoveryTrigger.networkRecovered);
    await pumpEventQueue();
    expect(syncs, before, reason: 'only a verified bound server asks');

    await uploads.recover(RecoveryTrigger.boundServerBack);
    await pumpEventQueue();
    expect(syncs, before + 1);
    expect(sync.owed, isFalse);
  });
}
