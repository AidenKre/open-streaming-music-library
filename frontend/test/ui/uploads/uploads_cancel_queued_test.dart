// The X of a row that reads "Waiting" on the real Uploads page, over the real
// upload manager and the real overview provider, cancels the file: the
// intent is written as cancelling, the DELETE is sent and no PUT is ever
// started for it. The tests of the manager (called directly) and of the page
// (a fake controller with a row built to be cancellable) each cover one link;
// this one taps through the whole chain, so a row whose X is disabled, not
// bound or not written to the database fails here.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/uploads/uploads_page.dart';

import '../../helpers/fake_session_service.dart';
import '../../helpers/test_offline.dart';
import '../../helpers/upload_manager_harness.dart';
import '../browse_harness.dart';
import '../fake_session_controls.dart';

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
/// or offline mode is on (the page's offline mode is set by its wrap).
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
Future<void> _resume(UploadHarness h, _Pause pause, {TestOffline? page}) async {
  switch (pause) {
    case _Pause.checkFailed:
      await h.verify();
    case _Pause.offline:
      page?.set(false);
      h.offline = false;
      _networkRecovered(h);
      await h.pump();
  }
}

/// Ends [pause] under the page: the manager's pass runs in the test's zone,
/// so nothing here waits for it ([_until] does).
Future<void> _resumeUnderPage(
  WidgetTester tester,
  UploadHarness h,
  _Pause pause,
  TestOffline page,
) async {
  switch (pause) {
    case _Pause.checkFailed:
      await tester.runAsync(
        () async => unawaited(h.gate.gate.startConnection('http://test')),
      );
      // The check is asked for when the gate's probe is pending: waited for on
      // the test's own clock, so a check that never starts ends the test.
      await _until(
        tester,
        h,
        () async => h.gate.pendingProbes > 0,
        'the check started',
      );
      await tester.runAsync(() async => h.gate.respond(h.instanceId));
    case _Pause.offline:
      page.set(false);
      h.offline = false;
      _networkRecovered(h);
  }
}

int _cancelsOf(UploadHarness h, String item) =>
    h.api.calls.where((c) => c == 'cancelItem $item').length;

/// The real page over [h]'s manager and gate; offline mode as [pause] says.
Widget _page(
  BrowseHarness browse,
  UploadHarness h,
  _Pause pause,
  NotifierUploadsVisibility visibility,
) => browse.wrap(
  const UploadsPage(),
  offline: pause == _Pause.offline,
  overrides: [
    sessionControlsProvider.overrideWithValue(FakeSessionControls()),
    sessionServiceProvider.overrideWithValue(FakeSessionService()),
    uploadsFeatureProvider.overrideWith((ref) async => _oneAtATime),
    uploadManagerProvider.overrideWithValue(h.manager),
    uploadsVisibilityProvider.overrideWithValue(visibility),
    serverBindingGateProvider.overrideWithValue(h.gate.gate),
  ],
);

/// Waits until [done] holds. Each round lets the database answer one read
/// (a real event, whenever it comes) and the page take what the streams
/// delivered. A thing that never happens ends the wait on the test's own
/// clock (a minute of pumped time) or after 30 seconds of real time.
Future<void> _until(
  WidgetTester tester,
  UploadHarness h,
  Future<bool> Function() done,
  String what,
) async {
  var pumped = Duration.zero;
  final real = Stopwatch()..start();
  while (!await done()) {
    if (pumped > const Duration(minutes: 1) ||
        real.elapsed > const Duration(seconds: 30)) {
      throw StateError('$what did not happen');
    }
    // A read that waits on a pass which only the pumped clock moves ends
    // after a short real time, so that the next pump can move it.
    await tester.runAsync(
      () => h.store
          .watchStateCounts(h.token)
          .first
          .timeout(const Duration(milliseconds: 200), onTimeout: () => {}),
    );
    await tester.pump(const Duration(milliseconds: 20));
    pumped += const Duration(milliseconds: 20);
  }
}

void main() {
  for (final pause in _Pause.values) {
    testWidgets('with ${pause.what} the X of a Queued row is on, cancels the '
        'file at once and sends nothing; one cancel goes out when '
        '${pause.back}, and no PUT for the file ever', (tester) async {
      final visibility = NotifierUploadsVisibility();
      addTearDown(visibility.dispose);
      final h = (await tester.runAsync(
        () => UploadHarness.create(visible: visibility.visible),
      ))!;
      final browse = (await tester.runAsync(() => BrowseHarness.create(h.db)))!;
      var disposed = false;
      Future<void> dispose() async {
        if (disposed) return;
        disposed = true;
        await browse.dispose();
        await h.dispose();
      }

      addTearDown(
        () => tester.runAsync(
          () =>
              dispose().timeout(const Duration(seconds: 10), onTimeout: () {}),
        ),
      );

      // One transfer at a time: the first file is sent, the other two wait.
      h.feature = _oneAtATime;
      await tester.runAsync(() async {
        await h.verify();
        await h.manager.addFiles([
          await h.file('a.flac', 'abc'),
          await h.file('b.flac', 'abcd'),
          await h.file('c.flac', 'abcde'),
        ]);
        await h.pump();
        await _pause(h, pause);
      });
      expect((await tester.runAsync(h.states))!, {
        'u-2': 'transferring',
        'u-3': 'allocated',
        'u-4': 'allocated',
      });
      final sentBefore = [...h.api.calls];
      final unverifiedBefore = h.api.callsBeforeVerified;

      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_page(browse, h, pause, visibility));

      final row = find.byKey(const ValueKey('upload-row-u-4'));
      await _until(
        tester,
        h,
        () async => row.evaluate().isNotEmpty,
        'the third file shown on the page',
      );
      final x = find.descendant(of: row, matching: find.byType(IconButton));
      expect(x, findsOneWidget);
      expect(
        tester.widget<IconButton>(x).onPressed,
        isNotNull,
        reason: 'Cancel works while transfers are paused',
      );

      await tester.ensureVisible(x);
      await tester.tap(x);
      await _until(
        tester,
        h,
        () async => (await tester.runAsync(h.states))!['u-4'] == 'cancelling',
        'the third file marked cancelling',
      );
      expect(h.api.calls, sentBefore, reason: 'nothing is sent while paused');

      await _resumeUnderPage(tester, h, pause, browse.offline);
      await _until(
        tester,
        h,
        () async => (await tester.runAsync(h.states))!['u-4'] == 'cancelled',
        'the server told of the cancel',
      );
      expect(_cancelsOf(h, 'u-4'), 1);

      // The file being sent ends; the second is sent, the cancelled never.
      h.api.openPuts.single.complete();
      await _until(
        tester,
        h,
        () async => h.api.puts.any((p) => p.itemUuid == 'u-3'),
        'the second file sent',
      );
      expect(h.api.puts.where((p) => p.itemUuid == 'u-4'), isEmpty);
      expect(_cancelsOf(h, 'u-4'), 1);
      expect(
        h.api.callsBeforeVerified,
        unverifiedBefore,
        reason: 'nothing is sent before the check passes',
      );

      await teardownTree(tester);
      // The manager's last pass runs in the test's zone: it is closed here,
      // with the zone pumped, before the files go.
      var closed = false;
      unawaited(h.manager.quiesce().then((_) => closed = true));
      await _until(tester, h, () async => closed, 'the manager closed');
      disposed = true;
      await tester.runAsync(() async {
        await h.dispose();
        await browse.dispose();
      });
    });

    testWidgets('with ${pause.what} an upload\'s Cancel on its line ends its '
        'never-sent files at once; nothing is sent then or when '
        '${pause.back}', (tester) async {
      final visibility = NotifierUploadsVisibility();
      addTearDown(visibility.dispose);
      final h = (await tester.runAsync(
        () => UploadHarness.create(visible: visibility.visible),
      ))!;
      final browse = (await tester.runAsync(() => BrowseHarness.create(h.db)))!;
      var disposed = false;
      Future<void> dispose() async {
        if (disposed) return;
        disposed = true;
        await browse.dispose();
        await h.dispose();
      }

      addTearDown(
        () => tester.runAsync(
          () =>
              dispose().timeout(const Duration(seconds: 10), onTimeout: () {}),
        ),
      );

      // The upload is stored while paused: its batch was never sent.
      h.feature = _oneAtATime;
      final runId = (await tester.runAsync(() async {
        await h.verify();
        await _pause(h, pause);
        await h.manager.addFiles([
          await h.file('a.flac', 'abc'),
          await h.file('b.flac', 'abcd'),
        ]);
        await h.pump();
        return (await h.runs.forBinding(h.token)).single.runId;
      }))!;
      final sentBefore = [...h.api.calls];
      final unverifiedBefore = h.api.callsBeforeVerified;

      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_page(browse, h, pause, visibility));

      final line = find.byKey(ValueKey('upload-run-$runId'));
      await _until(
        tester,
        h,
        () async => line.evaluate().isNotEmpty,
        "the upload's line shown on the page",
      );
      final cancel = find.descendant(
        of: line,
        matching: find.widgetWithText(TextButton, 'Cancel'),
      );
      expect(cancel, findsOneWidget);
      expect(
        tester.widget<TextButton>(cancel).onPressed,
        isNotNull,
        reason: 'Cancel works while transfers are paused',
      );

      await tester.tap(cancel);
      await _until(
        tester,
        h,
        () async => find.text('Cancel upload').evaluate().isNotEmpty,
        "the upload's Cancel asks first",
      );
      // Nothing has been read from the server while paused.
      expect(
        find.text(
          'Files that are queued or still uploading are cancelled. '
          'Files that already finished uploading are kept.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel upload'));
      await _until(
        tester,
        h,
        () async =>
            (await tester.runAsync(() => h.runs.find(h.token, runId)))?.state ==
            'cancelled',
        'the upload cancelled',
      );
      expect((await tester.runAsync(h.states))!.values.toSet(), {'cancelled'});
      expect(h.api.calls, sentBefore, reason: 'nothing is sent while paused');

      // The page's listing is read once the server can be reached: the pass
      // that would have allocated the upload has run by then.
      await _resumeUnderPage(tester, h, pause, browse.offline);
      await _until(
        tester,
        h,
        () async =>
            h.api.calls.where((c) => c == 'listBatches').length >
            sentBefore.where((c) => c == 'listBatches').length,
        'a pass that reached the server',
      );
      // The server never had these files: nothing is allocated, sent or
      // cancelled there.
      expect(
        h.api.calls.where(
          (c) => c.startsWith('allocate') || c.startsWith('cancelItem'),
        ),
        isEmpty,
      );
      expect(h.api.puts, isEmpty);
      expect((await tester.runAsync(h.states))!.values.toSet(), {'cancelled'});
      expect(
        h.api.callsBeforeVerified,
        unverifiedBefore,
        reason: 'nothing is sent before the check passes',
      );

      await teardownTree(tester);
      // The manager's last pass runs in the test's zone: it is closed here,
      // with the zone pumped, before the files go.
      var closed = false;
      unawaited(h.manager.quiesce().then((_) => closed = true));
      await _until(tester, h, () async => closed, 'the manager closed');
      disposed = true;
      await tester.runAsync(() async {
        await h.dispose();
        await browse.dispose();
      });
    });

    testWidgets('with ${pause.what} the X of a file the server never had '
        'counts it cancelled, not in progress, on the page and in its '
        'upload\'s tally; when ${pause.back} nothing is sent for it, and the '
        'counts stay true', (tester) async {
      final visibility = NotifierUploadsVisibility();
      addTearDown(visibility.dispose);
      final h = (await tester.runAsync(
        () => UploadHarness.create(visible: visibility.visible),
      ))!;
      final browse = (await tester.runAsync(() => BrowseHarness.create(h.db)))!;
      var disposed = false;
      Future<void> dispose() async {
        if (disposed) return;
        disposed = true;
        await browse.dispose();
        await h.dispose();
      }

      addTearDown(
        () => tester.runAsync(
          () =>
              dispose().timeout(const Duration(seconds: 10), onTimeout: () {}),
        ),
      );

      // The file is stored while paused: its batch was never sent.
      h.feature = _oneAtATime;
      final runId = (await tester.runAsync(() async {
        await h.verify();
        await _pause(h, pause);
        await h.manager.addFiles([await h.file('a.flac', 'abc')]);
        await h.pump();
        return (await h.runs.forBinding(h.token)).single.runId;
      }))!;
      final item = (await tester.runAsync(h.states))!.keys.single;
      expect((await tester.runAsync(h.states))![item], 'allocating');
      final sentBefore = [...h.api.calls];

      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_page(browse, h, pause, visibility));

      final row = find.byKey(ValueKey('upload-row-$item'));
      final line = find.byKey(ValueKey('upload-run-$runId'));
      await _until(
        tester,
        h,
        () async => row.evaluate().isNotEmpty && line.evaluate().isNotEmpty,
        'the file and its upload shown on the page',
      );
      expect(find.text('1 file · 1 in progress'), findsOneWidget);
      expect(
        find.descendant(of: line, matching: find.text('1 file · 1 queued')),
        findsOneWidget,
      );

      // The page's headline and the upload's tally, while it is cancelled.
      void expectCountedCancelled(String when) {
        expect(find.textContaining('in progress'), findsNothing, reason: when);
        expect(find.textContaining('queued'), findsNothing, reason: when);
        expect(
          find.text('1 file · 1 cancelled'),
          findsNWidgets(2),
          reason: when,
        );
        expect(
          find.descendant(
            of: line,
            matching: find.text('1 file · 1 cancelled'),
          ),
          findsOneWidget,
          reason: when,
        );
      }

      final x = find.descendant(of: row, matching: find.byType(IconButton));
      await tester.ensureVisible(x);
      await tester.tap(x);
      await _until(
        tester,
        h,
        () async => (await tester.runAsync(h.states))![item] == 'cancelling',
        'the file marked cancelling',
      );
      await _until(
        tester,
        h,
        () async => find
            .descendant(of: row, matching: find.textContaining('Cancelling'))
            .evaluate()
            .isNotEmpty,
        'the row read cancelling',
      );
      // The counts follow a write at most half a second later.
      await _until(
        tester,
        h,
        () async => find.text('1 file · 1 cancelled').evaluate().length == 2,
        'the counts read cancelled',
      );
      expectCountedCancelled('while paused');
      expect(h.api.calls, sentBefore, reason: 'nothing is sent while paused');

      await _resumeUnderPage(tester, h, pause, browse.offline);
      await _until(
        tester,
        h,
        () async =>
            h.api.calls.where((c) => c == 'listBatches').length >
            sentBefore.where((c) => c == 'listBatches').length,
        'a pass that reached the server',
      );
      await _until(
        tester,
        h,
        () async => find
            .descendant(of: row, matching: find.textContaining('Cancelled'))
            .evaluate()
            .isNotEmpty,
        'the row read cancelled',
      );
      expect((await tester.runAsync(h.states))![item], 'cancelled');
      // The server never had the file: nothing is allocated or cancelled
      // there.
      expect(
        h.api.calls.where(
          (c) => c.startsWith('allocate') || c.startsWith('cancelItem'),
        ),
        isEmpty,
      );
      await _until(
        tester,
        h,
        () async => find.text('1 file · 1 cancelled').evaluate().length == 2,
        'the counts read cancelled',
      );
      expectCountedCancelled('the cancel confirmed');
      expect(h.api.puts, isEmpty);

      await teardownTree(tester);
      // The manager's last pass runs in the test's zone: it is closed here,
      // with the zone pumped, before the files go.
      var closed = false;
      unawaited(h.manager.quiesce().then((_) => closed = true));
      await _until(tester, h, () async => closed, 'the manager closed');
      disposed = true;
      await tester.runAsync(() async {
        await h.dispose();
        await browse.dispose();
      });
    });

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

  testWidgets('the X of a Queued row on the real page cancels the file and no '
      'PUT is sent for it', (tester) async {
    final visibility = NotifierUploadsVisibility();
    addTearDown(visibility.dispose);
    // Real file and database work runs outside the test's fake clock.
    final h = (await tester.runAsync(
      () => UploadHarness.create(visible: visibility.visible),
    ))!;
    final browse = (await tester.runAsync(() => BrowseHarness.create(h.db)))!;
    var disposed = false;
    Future<void> dispose() async {
      if (disposed) return;
      disposed = true;
      await browse.dispose();
      await h.dispose();
    }

    addTearDown(
      () => tester.runAsync(
        () => dispose().timeout(const Duration(seconds: 10), onTimeout: () {}),
      ),
    );

    // One transfer at a time: the first file is sent, the other two wait for
    // a slot and read "Waiting".
    h.feature = _oneAtATime;
    await tester.runAsync(() async {
      await h.verify();
      await h.manager.addFiles([
        await h.file('a.flac', 'abc'),
        await h.file('b.flac', 'abcd'),
        await h.file('c.flac', 'abcde'),
      ]);
      await h.pump();
    });
    final states = (await tester.runAsync(h.states))!;
    expect(states, {
      'u-2': 'transferring',
      'u-3': 'allocated',
      'u-4': 'allocated',
    }, reason: 'the third file waits for a slot');

    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      browse.wrap(
        const UploadsPage(),
        overrides: [
          sessionControlsProvider.overrideWithValue(FakeSessionControls()),
          sessionServiceProvider.overrideWithValue(FakeSessionService()),
          uploadsFeatureProvider.overrideWith((ref) async => _oneAtATime),
          uploadManagerProvider.overrideWithValue(h.manager),
          uploadsVisibilityProvider.overrideWithValue(visibility),
        ],
      ),
    );

    // Waits until [done] holds. Each round lets the database answer one read
    // (a real event, whenever it comes) and the page take what the streams
    // delivered. A thing that never happens ends the wait on the test's own
    // clock, not the machine's: a minute of pumped time.
    Future<void> until(Future<bool> Function() done, String what) async {
      var pumped = Duration.zero;
      while (!await done()) {
        if (pumped > const Duration(minutes: 1)) {
          throw StateError('$what did not happen');
        }
        await tester.runAsync(() => h.store.watchStateCounts(h.token).first);
        await tester.pump(const Duration(milliseconds: 20));
        pumped += const Duration(milliseconds: 20);
      }
    }

    final row = find.byKey(const ValueKey('upload-row-u-4'));
    await until(
      () async => row.evaluate().isNotEmpty,
      'the third file shown on the page',
    );
    expect(
      find.descendant(of: row, matching: find.textContaining('Waiting')),
      findsOneWidget,
    );
    final x = find.descendant(
      of: row,
      matching: find.byTooltip('Cancel upload'),
    );
    expect(x, findsOneWidget);

    // A real tap: the default warns when the X is not hit.
    await tester.ensureVisible(x);
    await tester.tap(x);
    await until(
      () async => (await tester.runAsync(h.states))!['u-4'] == 'cancelled',
      'the third file cancelled',
    );

    expect(h.api.calls, contains('cancelItem u-4'));
    expect(
      find.descendant(of: row, matching: find.textContaining('Cancelled')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.byTooltip('Cancel upload')),
      findsNothing,
    );

    // The slot of the file being sent is freed: the second file is sent, the
    // cancelled one never is.
    h.api.openPuts.single.complete();
    await until(
      () async => h.api.puts.any((p) => p.itemUuid == 'u-3'),
      'the second file sent',
    );
    expect(h.api.puts.where((p) => p.itemUuid == 'u-4'), isEmpty);
    expect((await tester.runAsync(h.states))!['u-4'], 'cancelled');

    await teardownTree(tester);
    disposed = true;
    await tester.runAsync(() async {
      await h.dispose();
      await browse.dispose();
    });
  });
}
