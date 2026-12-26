import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/today.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/fake_clock.dart';
import '../helpers/test_container.dart';
import '../helpers/test_zones.dart';

void main() {
  testWidgets("the day changes at the listener's midnight, also after a day "
      'of 23 hours', (tester) async {
    // Saturday 7 March 2026, 23:00. The clocks go forward on Sunday.
    final clock = FakeClock(startUtcMs: utcMs(2026, 3, 8, 7));
    final container = _container(clock);
    final days = <int>[];
    container.listen(
      todayProvider,
      (_, today) => days.add(today.day),
      fireImmediately: true,
    );
    Future<void> pass(Duration time) async {
      clock.advance(time);
      await tester.pump(time);
    }

    await pass(const Duration(minutes: 59));
    expect(days, [7]);
    await pass(const Duration(minutes: 1));
    expect(days, [7, 8]);
    await pass(const Duration(hours: 22, minutes: 59));
    expect(days, [7, 8]);
    await pass(const Duration(minutes: 1));
    expect(days, [7, 8, 9]);
    container.dispose();
  });

  testWidgets('a day that passed while the device slept with the app in front '
      'is told within a minute', (tester) async {
    final clock = FakeClock(startUtcMs: utcMs(2026, 12, 3, 18));
    final container = _container(clock);
    container.listen(todayProvider, (_, _) {});
    expect(container.read(todayProvider), DateTime.utc(2026, 12, 3));

    // The timers stood still meanwhile.
    clock.advance(const Duration(days: 2));
    await tester.pump(const Duration(minutes: 1));
    expect(container.read(todayProvider), DateTime.utc(2026, 12, 5));
    container.dispose();
  });

  test('a day that passed while the device slept is told once the app is in '
      'front again', () async {
    final clock = FakeClock(startUtcMs: utcMs(2026, 12, 3, 18));
    final container = _container(clock);
    container.listen(todayProvider, (_, _) {});
    final isInFront = container.read(appIsInFrontProvider.notifier)
      ..changed(false);
    expect(container.read(todayProvider), DateTime.utc(2026, 12, 3));

    clock.advance(const Duration(days: 2));
    isInFront.changed(true);
    expect(container.read(todayProvider), DateTime.utc(2026, 12, 5));
    container.dispose();
  });
}

ProviderContainer _container(FakeClock clock) => testContainer(
  clock: clock,
  disposeAtEnd: false,
  overrides: [zoneOffsetProvider.overrideWithValue(pacificZone)],
);
