import 'dart:async';

import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/clock.dart';
import 'package:riverpod/riverpod.dart';

/// Today on the listener's calendar, as a UTC midnight. It becomes the next day
/// within a minute of the listener's midnight. It looks at the clock again and
/// again, as a timer that waits for midnight stands still while the device
/// sleeps.
final todayProvider = Provider.autoDispose<DateTime>((ref) {
  // Coming back to the front does not wait for the next look.
  ref.watch(appIsInFrontProvider);
  final clock = ref.watch(clockProvider);
  final offsetAt = ref.watch(zoneOffsetProvider);
  DateTime dayNow() => localDateOf(clock.nowUtcMs(), offsetAt: offsetAt);
  final today = dayNow();
  final timer = Timer.periodic(const Duration(minutes: 1), (_) {
    if (dayNow() != today) ref.invalidateSelf();
  });
  ref.onDispose(timer.cancel);
  return today;
});
