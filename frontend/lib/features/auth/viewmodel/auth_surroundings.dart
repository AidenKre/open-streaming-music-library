import 'package:frontend/database/database.dart' show databaseVersionRefusalIn;
import 'package:frontend/features/auth/viewmodel/auth_state.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/services/account_rules.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/clock.dart';
import 'package:riverpod/riverpod.dart';

/// Whether rain falls behind the pages before the app is open.
final authRainProvider = Provider<bool>(
  (ref) => ref.watch(allowedMotionProvider.select((allowed) => allowed.rain)),
);

/// The words for the time of a sign-in, in the device's time zone.
final authTimesProvider = Provider<DeviceTimeFormatter>(
  (ref) => DeviceTimeFormatter(offsetAt: ref.watch(zoneOffsetProvider)),
);

/// What a new password has to be.
const passwordRule = 'At least $minPasswordLength characters.';

/// The state for [error] where it is the refusal of the database, which another
/// version of the app made; else null.
AuthState? databaseStateOf(Object error) {
  final refusal = databaseVersionRefusalIn(error);
  if (refusal == null) return null;
  return refusal.found > refusal.expected
      ? const AuthDatabaseNewer()
      : const AuthDatabaseOlder();
}
