import 'dart:ui' show AppLifecycleState;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/history_sync_triggers.dart';
import 'package:frontend/services/history/listen_recorder.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';

import '../helpers/devices.dart';

class _Triggers extends HistorySyncTriggers {
  _Triggers() : super(request: (_) {});
  final foreground = <bool>[];
  @override
  void setForeground(bool value) => foreground.add(value);
}

class _Recovery extends RecoveryService {
  _Recovery(super.ref);
  final runs = <RecoveryTrigger>[];
  @override
  Future<void> runFor(RecoveryTrigger trigger) async => runs.add(trigger);
}

class _Recorder implements ListenRecorder {
  final states = <AppLifecycleState>[];
  @override
  Future<void> appLifecycleChanged(AppLifecycleState state) async =>
      states.add(state);
  @override
  Future<void> start() async {}
  @override
  Future<void> checkpoint() async {}
  @override
  Future<void> quiesce() async {}
  @override
  Future<void> get idle async {}
}

void _inFront() {
  for (final (name, device, behindWithoutFocus) in [
    ('a phone', iPhoneDevice, true),
    ('a computer', macDevice, false),
  ]) {
    test('$name: the app is in front until it is told otherwise', () {
      final container = ProviderContainer(
        overrides: [
          capabilitiesProvider.overrideWithValue(device),
          historySyncTriggersProvider.overrideWithValue(_Triggers()),
          recoveryServiceProvider.overrideWith(_Recovery.new),
        ],
      );
      addTearDown(container.dispose);
      bool inFrontAfter(AppLifecycleState state) {
        container.read(appLifecycleServiceProvider).changed(state);
        return container.read(appIsInFrontProvider);
      }

      expect(container.read(appIsInFrontProvider), isTrue);
      expect(
        inFrontAfter(AppLifecycleState.inactive),
        behindWithoutFocus ? isFalse : isTrue,
      );
      expect(inFrontAfter(AppLifecycleState.hidden), isFalse);
      expect(inFrontAfter(AppLifecycleState.resumed), isTrue);
    });
  }
}

void main() {
  group('in front', _inFront);

  late _Triggers triggers;
  late _Recovery recovery;
  late _Recorder recorder;
  var recorderBuilds = 0;

  ProviderContainer scope([Capabilities? device]) {
    triggers = _Triggers();
    recorder = _Recorder();
    recorderBuilds = 0;
    final c = ProviderContainer(
      overrides: [
        if (device != null) capabilitiesProvider.overrideWithValue(device),
        historySyncTriggersProvider.overrideWithValue(triggers),
        recoveryServiceProvider.overrideWith(
          (ref) => recovery = _Recovery(ref),
        ),
        listenRecorderProvider.overrideWith((ref) {
          recorderBuilds++;
          return recorder;
        }),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test(
    'resume: foreground, app-resume recovery, and the recorder hears it',
    () {
      final c = scope();
      c.listen(listenRecorderProvider, (_, _) {}); // started by the wiring
      c.read(appLifecycleServiceProvider).changed(AppLifecycleState.resumed);
      expect(triggers.foreground, [true]);
      expect(recovery.runs, [RecoveryTrigger.appResume]);
      expect(recorder.states, [AppLifecycleState.resumed]);
    },
  );

  test('background: not foreground, no recovery; the recorder checkpoints', () {
    final c = scope();
    c.read(recoveryServiceProvider);
    c.listen(listenRecorderProvider, (_, _) {});
    c.read(appLifecycleServiceProvider).changed(AppLifecycleState.paused);
    expect(triggers.foreground, [false]);
    expect(recovery.runs, isEmpty);
    expect(recorder.states, [AppLifecycleState.paused]);
  });

  test('a recorder is never built by a lifecycle change', () {
    final c = scope();
    c.read(appLifecycleServiceProvider).changed(AppLifecycleState.hidden);
    expect(recorderBuilds, 0);
  });

  for (final (name, device) in [
    ('android', androidDevice),
    ('iOS', iPhoneDevice),
  ]) {
    for (final state in AppLifecycleState.values) {
      test('$name ${state.name}: history polls only when resumed; '
          'the recorder hears every state', () {
        final c = scope(device);
        c.read(recoveryServiceProvider);
        c.listen(listenRecorderProvider, (_, _) {});
        c.read(appLifecycleServiceProvider).changed(state);
        expect(triggers.foreground, [state == AppLifecycleState.resumed]);
        expect(
          recovery.runs,
          state == AppLifecycleState.resumed
              ? [RecoveryTrigger.appResume]
              : <RecoveryTrigger>[],
        );
        expect(recorder.states, [state]);
      });
    }
  }

  // Desktop: `inactive` is a visible window without focus: the history
  // poll keeps running; only a hidden (or paused/detached) window
  // counts as background.
  for (final (name, device) in [
    ('macOS', macDevice),
    ('windows', windowsDevice),
    ('linux', linuxDevice),
  ]) {
    for (final state in AppLifecycleState.values) {
      final polls =
          state == AppLifecycleState.resumed ||
          state == AppLifecycleState.inactive;
      test('$name ${state.name}: history polls '
          '${polls ? 'while the window is visible' : 'not at all'}', () {
        final c = scope(device);
        c.read(recoveryServiceProvider);
        c.listen(listenRecorderProvider, (_, _) {});
        c.read(appLifecycleServiceProvider).changed(state);
        expect(triggers.foreground, [polls]);
        // Recovery still runs only on a real resume (focus regained).
        expect(
          recovery.runs,
          state == AppLifecycleState.resumed
              ? [RecoveryTrigger.appResume]
              : <RecoveryTrigger>[],
        );
        expect(recorder.states, [state]);
      });
    }
  }
}
