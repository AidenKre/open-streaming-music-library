import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_container.dart';

typedef _Case = ({
  AppSettings settings,
  FakeAccessibilityFeatures system,
  AllowedMotion allowed,
});

const _systemOff = FakeAccessibilityFeatures();
const _defaults = AppSettings();

AllowedMotion _nothing(
  ReduceMotion reduceMotion, {
  MotionStop stoppedBy = .reduceMotion,
}) => AllowedMotion(
  rain: false,
  animations: false,
  visualizer: false,
  reduceMotion: reduceMotion,
  stoppedBy: stoppedBy,
);

final _cases = <String, _Case>{
  'all moves by default': (
    settings: _defaults,
    system: _systemOff,
    allowed: const AllowedMotion(
      rain: true,
      animations: true,
      visualizer: true,
      reduceMotion: ReduceMotion.off,
    ),
  ),
  'the rain setting stops only the rain': (
    settings: _defaults.withValue(Setting.rain, false),
    system: _systemOff,
    allowed: const AllowedMotion(
      rain: false,
      animations: true,
      visualizer: true,
      reduceMotion: ReduceMotion.off,
    ),
  ),
  'reduce motion stops all, as the user chose': (
    settings: _defaults.withValue(Setting.reduceMotion, true),
    system: _systemOff,
    allowed: _nothing(ReduceMotion.chosenByUser),
  ),
  'battery saver stops all and is not reduce motion': (
    settings: _defaults.withValue(Setting.batterySaver, true),
    system: _systemOff,
    allowed: _nothing(ReduceMotion.off, stoppedBy: .batterySaver),
  ),
  'reduce motion is told before battery saver': (
    settings: _defaults
        .withValue(Setting.reduceMotion, true)
        .withValue(Setting.batterySaver, true),
    system: _systemOff,
    allowed: _nothing(ReduceMotion.chosenByUser),
  ),
  "iOS's flag alone stops all, forced by the system": (
    settings: _defaults,
    system: const FakeAccessibilityFeatures(reduceMotion: true),
    allowed: _nothing(ReduceMotion.forcedBySystem),
  ),
  "Android's and Linux's flag alone stops all, forced by the system": (
    settings: _defaults,
    system: const FakeAccessibilityFeatures(disableAnimations: true),
    allowed: _nothing(ReduceMotion.forcedBySystem),
  ),
  "the system's setting forces it on a user who chose it too": (
    settings: _defaults.withValue(Setting.reduceMotion, true),
    system: const FakeAccessibilityFeatures(reduceMotion: true),
    allowed: _nothing(ReduceMotion.forcedBySystem),
  ),
};

void main() {
  final dispatcher =
      TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher;
  tearDown(dispatcher.clearAccessibilityFeaturesTestValue);

  group('what may move:', () {
    for (final MapEntry(key: name, value: (:settings, :system, :allowed))
        in _cases.entries) {
      test(name, () async {
        dispatcher.accessibilityFeaturesTestValue = system;
        final container = testContainer(settings: settings);
        await container.read(settingsProvider.future);

        final answer = container.read(allowedMotionProvider);
        expect(answer.rain, allowed.rain, reason: 'rain');
        expect(answer.animations, allowed.animations, reason: 'animations');
        expect(answer.visualizer, allowed.visualizer, reason: 'visualizer');
        expect(answer.reduceMotion, allowed.reduceMotion);
        expect(answer.stoppedBy, allowed.stoppedBy, reason: 'stoppedBy');
      });
    }
  });

  _changedSettingsTest();
}

void _changedSettingsTest() {
  test('listeners hear of a changed answer and of nothing else', () async {
    SharedPreferences.setMockInitialValues({});
    final container = testContainer(offline: true);
    final heard = <(bool rain, bool animations, ReduceMotion)>[];
    container.listen(
      allowedMotionProvider,
      (_, now) => heard.add((now.rain, now.animations, now.reduceMotion)),
    );
    final settings = container.read(settingsProvider.notifier);

    settings.setStreamQualityTemporary('128');
    container.read(allowedMotionProvider);
    await settings.set(Setting.showRediscover, false);
    container.read(allowedMotionProvider);
    await settings.set(Setting.batterySaver, true);
    container.read(allowedMotionProvider);
    // Already still, but now for the user's own choice as well.
    await settings.set(Setting.reduceMotion, true);
    container.read(allowedMotionProvider);
    await settings.set(Setting.rain, false);
    container.read(allowedMotionProvider);
    await settings.set(Setting.batterySaver, false);
    container.read(allowedMotionProvider);
    await settings.set(Setting.reduceMotion, false);
    container.read(allowedMotionProvider);

    expect(heard, [
      (false, false, ReduceMotion.off),
      (false, false, ReduceMotion.chosenByUser),
      (false, true, ReduceMotion.off),
    ]);
  });
}
