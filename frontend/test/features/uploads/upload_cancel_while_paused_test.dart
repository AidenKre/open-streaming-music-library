// Cancel while the app's transfers are paused, because the server check failed
// or offline mode is on: the file is marked at once, nothing is sent before the
// pause ends, and then the server is told once, also after a restart. The first
// test goes the whole way from the row's Cancel on the Uploads page, over the
// real manager and overview: the tests of the manager and of the view model
// each cover one half of it.
import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';

import '../../helpers/shown_states.dart';
import '../../helpers/test_container.dart';
import '../../helpers/upload_manager_harness.dart';

const _oneAtATime = AdvertisedFeature(
  UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
  fromCache: false,
);

/// The two ways the app's transfers are paused, and how each ends.
enum _Pause {
  checkFailed('the server check failed', 'the check passes again'),
  offline('offline mode on', 'offline mode ends');

  const _Pause(this.what, this.back);
  final String what;
  final String back;
}

/// Pauses the manager's transfers as [pause] says: the gate's check fails,
/// or offline mode is on.
Future<void> _pause(UploadHarness h, _Pause pause) async {
  switch (pause) {
    case _Pause.checkFailed:
      unawaited(h.gate.gate.startConnection('http://test'));
      await h.pump();
      h.gate.fail(const SocketException('down'));
      await h.pump();
      expect(h.gate.gate.state, isA<BindingUnverified>());
    case _Pause.offline:
      h.offline = true;
  }
}

/// The app's own recovery edge for offline mode ending: the uploads member of
/// the recovery registry runs for `networkRecovered`, as `RecoveryService`
/// runs it, and asks the manager for a pass. A test does not ask for the pass
/// itself, so a recovery edge that stopped asking leaves the owed cancel
/// unsent here.
void _networkRecovered(UploadHarness h) {
  final c = ProviderContainer(
    overrides: [
      uploadManagerProvider.overrideWithValue(h.manager),
      serverBindingGateProvider.overrideWithValue(h.gate.gate),
    ],
  );
  try {
    // The member's request is made before its first await.
    unawaited(
      c
          .read(recoverablesProvider)
          .singleWhere((m) => m.recoveryPriority == RecoveryPriority.uploads)
          .recover(RecoveryTrigger.networkRecovered),
    );
  } finally {
    c.dispose();
  }
}

/// Ends [pause]: the check passes again, or offline mode ends and the
/// recovery edge asks the manager for a pass.
Future<void> _resume(UploadHarness h, _Pause pause) async {
  switch (pause) {
    case _Pause.checkFailed:
      await h.verify();
    case _Pause.offline:
      h.offline = false;
      _networkRecovered(h);
      await h.pump();
  }
}

int _cancelsOf(UploadHarness h, String item) =>
    h.api.calls.where((c) => c == 'cancelItem $item').length;

void main() {
  for (final pause in _Pause.values) {
    test(
      "with ${pause.what} a waiting row's Cancel is on and marks the file at "
      'once; the server is told once when ${pause.back}, and the file is '
      'never sent',
      () async {
        final h = await UploadHarness.create();
        addTearDown(h.dispose);
        h.feature = _oneAtATime;
        await h.verify();
        await h.manager.addFiles([
          await h.file('a.flac', 'abc'),
          await h.file('b.flac', 'abcd'),
          await h.file('c.flac', 'abcde'),
        ]);
        await h.pump();
        await _pause(h, pause);
        expect((await h.states())['u-4'], 'allocated');
        final sentBefore = [...h.api.calls];

        final visibility = NotifierUploadsVisibility();
        addTearDown(visibility.dispose);
        final c = testContainer(
          db: h.db,
          gate: h.gate.gate,
          offline: pause == _Pause.offline,
          overrides: [
            uploadManagerProvider.overrideWithValue(h.manager),
            uploadsFeatureProvider.overrideWith((ref) async => _oneAtATime),
            uploadsVisibilityProvider.overrideWithValue(visibility),
          ],
        );
        final cancelled = h.store
            .watchStateCounts(h.token)
            .firstWhere(
              (counts) => counts.containsKey(UploadItemState.cancelling),
            );
        // Watched to the end: a command acts on a row of the watched page.
        c.listen(uploadsStateProvider, (_, _) {});
        await c.shows(uploadsStateProvider, (state) => state.rowCount == 3);
        c.read(uploadsCommandsProvider).pressRowAction('u-4', .cancel);
        await cancelled;
        expect((await h.states())['u-4'], 'cancelling');
        expect(h.api.calls, sentBefore, reason: 'nothing is sent while paused');

        await _resume(h, pause);
        await h.pump();
        expect((await h.states())['u-4'], 'cancelled');
        expect(_cancelsOf(h, 'u-4'), 1);

        // The file being sent ends; the second is sent, the cancelled never.
        h.api.openPuts.single.complete();
        await h.pump();
        expect(h.api.puts.map((p) => p.itemUuid), ['u-2', 'u-3']);
        expect(_cancelsOf(h, 'u-4'), 1);
      },
    );

    test('a file cancelled with ${pause.what} is not forgotten by a restart: '
        'the server is told once when ${pause.back}', () async {
      final h = await UploadHarness.create();
      addTearDown(h.dispose);
      h.feature = _oneAtATime;
      await h.verify();
      await h.manager.addFiles([
        await h.file('a.flac', 'abc'),
        await h.file('b.flac', 'abcd'),
      ]);
      await h.pump();
      await _pause(h, pause);
      expect(await h.states(), {'u-2': 'transferring', 'u-3': 'allocated'});
      final sentBefore = [...h.api.calls];

      await h.manager.cancel('u-3');
      expect((await h.states())['u-3'], 'cancelling');

      // The app restarts while still paused.
      await h.manager.quiesce();
      h.manager = h.build();
      h.manager.start();
      await h.pump();
      expect(h.api.calls, sentBefore, reason: 'nothing is sent while paused');
      expect((await h.states())['u-3'], 'cancelling');

      await _resume(h, pause);
      await h.pump();
      expect(_cancelsOf(h, 'u-3'), 1);
      expect((await h.states())['u-3'], 'cancelled');
      expect(h.api.puts.where((p) => p.itemUuid == 'u-3'), isEmpty);
    });

    test(
      'the file being sent when ${pause.what} is cancelled at once: its '
      'send is aborted, a late answer of the server changes nothing, and '
      'it ends cancelled once the server is told when ${pause.back}',
      () async {
        final h = await UploadHarness.create();
        addTearDown(h.dispose);
        h.feature = _oneAtATime;
        await h.verify();
        await h.manager.addFiles([
          await h.file('a.flac', 'abc'),
          await h.file('b.flac', 'abcd'),
        ]);
        await h.pump();
        await _pause(h, pause);
        expect(await h.states(), {'u-2': 'transferring', 'u-3': 'allocated'});
        final inFlight = h.api.openPuts.single;
        expect(inFlight.itemUuid, 'u-2');
        final sentBefore = [...h.api.calls];

        await h.manager.cancel('u-2');
        await h.pump();
        expect((await h.states())['u-2'], 'cancelling');
        expect(
          inFlight.aborted,
          isTrue,
          reason: 'the send of the cancelled file is ended at once',
        );

        // The server stored the body before the abort reached it.
        inFlight.complete();
        await h.pump();
        expect((await h.states())['u-2'], 'cancelling');
        expect(h.api.calls, sentBefore, reason: 'nothing is sent while paused');

        await _resume(h, pause);
        await h.pump();
        expect((await h.states())['u-2'], 'cancelled');
        expect(_cancelsOf(h, 'u-2'), 1);
        // The slot is free at once: the next file is sent without a wait for
        // the cancelled one's retry pace.
        expect(h.api.puts.map((p) => p.itemUuid), ['u-2', 'u-3']);
      },
    );

    test('the file being sent when ${pause.what} is cancelled at once: a '
        'success of its send that arrives late changes nothing, and it ends '
        'cancelled once the server is told when ${pause.back}', () async {
      final h = await UploadHarness.create();
      addTearDown(h.dispose);
      // Runs before dispose: a send that ignores the abort must be settled
      // for the manager to close, also when an expectation failed.
      addTearDown(() {
        for (final put in h.api.openPuts) {
          put.complete();
        }
      });
      h.api.putsIgnoreAbort = true;
      h.feature = _oneAtATime;
      await h.verify();
      await h.manager.addFiles([
        await h.file('a.flac', 'abc'),
        await h.file('b.flac', 'abcd'),
      ]);
      await h.pump();
      await _pause(h, pause);
      expect(await h.states(), {'u-2': 'transferring', 'u-3': 'allocated'});
      final inFlight = h.api.openPuts.single;
      expect(inFlight.itemUuid, 'u-2');
      final sentBefore = [...h.api.calls];

      await h.manager.cancel('u-2');
      await h.pump();
      expect((await h.states())['u-2'], 'cancelling');

      // The server stored the body before the abort reached it: the send
      // ends in success after the cancel.
      expect(inFlight.isSettled, isFalse);
      inFlight.complete();
      await h.pump();
      expect((await h.states())['u-2'], 'cancelling');
      expect(h.api.calls, sentBefore, reason: 'nothing is sent while paused');

      await _resume(h, pause);
      await h.pump();
      expect((await h.states())['u-2'], 'cancelled');
      expect(_cancelsOf(h, 'u-2'), 1);
    });
  }
}
