import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/capabilities.dart';

import '../helpers/devices.dart';

/// The macOS runner's end of the channel.
class _Runner {
  _Runner(this._messenger, Future<Object?> Function() answer) {
    _messenger.setMockMethodCallHandler(SystemReduceMotion.channel, (call) {
      asked.add(call.method);
      return answer();
    });
    addTearDown(
      () =>
          _messenger.setMockMethodCallHandler(SystemReduceMotion.channel, null),
    );
  }

  final TestDefaultBinaryMessenger _messenger;
  final asked = <String>[];

  /// The setting was changed to [reduced].
  Future<void> change({required bool reduced}) =>
      _messenger.handlePlatformMessage(
        SystemReduceMotion.channel.name,
        SystemReduceMotion.channel.codec.encodeMethodCall(
          MethodCall('changed', reduced),
        ),
        null,
      );
}

/// The app's scope on [device], with everything it said since it was built.
({ProviderContainer scope, List<bool> said}) _scopeOn(Capabilities device) {
  final scope = ProviderContainer.test(
    overrides: [capabilitiesProvider.overrideWithValue(device)],
  );
  final said = <bool>[];
  scope.listen(
    systemReduceMotionProvider,
    (_, reduced) => said.add(reduced),
    fireImmediately: true,
  );
  return (scope: scope, said: said);
}

void main() {
  _flagTests();
  _runnerAnswerTests();
  _runnerChangeTests();
}

void _flagTests() {
  for (final (name, device, on) in [
    ('iOS', iPhoneDevice, const FakeAccessibilityFeatures(reduceMotion: true)),
    (
      'Android',
      androidDevice,
      const FakeAccessibilityFeatures(disableAnimations: true),
    ),
    (
      'Linux',
      linuxDevice,
      const FakeAccessibilityFeatures(disableAnimations: true),
    ),
  ]) {
    testWidgets("the answer follows $name's flag and asks no runner", (
      tester,
    ) async {
      final dispatcher = tester.platformDispatcher;
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      final runner = _Runner(
        tester.binding.defaultBinaryMessenger,
        () async => true,
      );
      final (:scope, :said) = _scopeOn(device);
      final model = scope.read(systemReduceMotionProvider.notifier);

      for (final features in [on, const FakeAccessibilityFeatures()]) {
        dispatcher.accessibilityFeaturesTestValue = features;
        model.accessibilityFeaturesChanged();
      }
      await tester.pump();

      expect(said, [false, true, false]);
      expect(runner.asked, isEmpty);
    });
  }
}

void _runnerAnswerTests() {
  testWidgets('on macOS the answer is no until the runner has answered', (
    tester,
  ) async {
    final answer = Completer<bool>();
    final runner = _Runner(
      tester.binding.defaultBinaryMessenger,
      () => answer.future,
    );
    final (:scope, :said) = _scopeOn(macDevice);
    // A change of another accessibility setting is no answer of the runner.
    scope
        .read(systemReduceMotionProvider.notifier)
        .accessibilityFeaturesChanged();
    await tester.pump();
    expect(runner.asked, ['reducesMotion']);
    expect(said, [false]);

    answer.complete(true);
    await tester.pump();
    expect(said, [false, true]);

    scope
        .read(systemReduceMotionProvider.notifier)
        .accessibilityFeaturesChanged();
    expect(said, [false, true]);
  });

  for (final (name, answer) in <(String, Future<Object?> Function())>[
    ('fails', () async => throw PlatformException(code: 'gone')),
    ('is not there', () async => throw MissingPluginException()),
    ('answers nothing', () async => null),
  ]) {
    testWidgets('a runner that $name means no, and is still heard later', (
      tester,
    ) async {
      final runner = _Runner(tester.binding.defaultBinaryMessenger, answer);
      final (scope: _, :said) = _scopeOn(macDevice);
      await tester.pump();
      expect(said, [false]);

      await runner.change(reduced: true);
      expect(said, [false, true]);
    });
  }
}

void _runnerChangeTests() {
  testWidgets('a change while the app runs on macOS changes the answer', (
    tester,
  ) async {
    final runner = _Runner(
      tester.binding.defaultBinaryMessenger,
      () async => true,
    );
    final (scope: _, :said) = _scopeOn(macDevice);
    await tester.pump();

    await runner.change(reduced: false);
    // The notice also comes for the other display settings.
    await runner.change(reduced: false);
    await runner.change(reduced: true);

    expect(said, [false, true, false, true]);
  });

  testWidgets('a change wins over the older answer that arrives after it', (
    tester,
  ) async {
    final answer = Completer<bool>();
    final runner = _Runner(
      tester.binding.defaultBinaryMessenger,
      () => answer.future,
    );
    final (scope: _, :said) = _scopeOn(macDevice);

    await runner.change(reduced: true);
    answer.complete(false);
    await tester.pump();

    expect(said, [false, true]);
  });

  testWidgets('a new scope still hears changes after the old one is gone', (
    tester,
  ) async {
    final runner = _Runner(
      tester.binding.defaultBinaryMessenger,
      () async => false,
    );
    final old = _scopeOn(macDevice);
    final next = _scopeOn(macDevice);
    await tester.pump();
    // The app builds the scope of a new sign-in before it drops the last one.
    old.scope.dispose();

    await runner.change(reduced: true);

    expect(next.said, [false, true]);
  });
}
