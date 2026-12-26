import 'dart:async';

import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/clock.dart';
import 'package:riverpod/riverpod.dart';

/// Today on the listener's calendar, as a UTC midnight. It becomes the next day
/// at the listener's midnight, or once the app is in front again after that.
final todayProvider = Provider.autoDispose<DateTime>((ref) {
  // A timer stands still while the device sleeps.
  ref.watch(appIsInFrontProvider);
  final offsetAt = ref.watch(zoneOffsetProvider);
  final now = ref.watch(clockProvider).nowUtcMs();
  final today = LocalDayRange(localDateOf(now, offsetAt: offsetAt));
  final midnight = today.resolve(now, offsetAt: offsetAt).endUtcMs;
  final timer = Timer(
    Duration(milliseconds: midnight - now),
    ref.invalidateSelf,
  );
  ref.onDispose(timer.cancel);
  return today.firstDate;
});
