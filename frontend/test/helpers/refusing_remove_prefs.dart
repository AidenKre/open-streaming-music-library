import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The real preferences, except that removing [refuse] is refused (the
/// platform answers false, or throws when [throws]). Records every key asked
/// to be removed.
class RefusingRemovePrefs extends Fake implements SharedPreferences {
  RefusingRemovePrefs(this._real, {required this.refuse, this.throws = false});
  final SharedPreferences _real;
  final String refuse;
  final bool throws;
  final removed = <String>[];
  @override
  Object? get(String key) => _real.get(key);
  @override
  bool? getBool(String key) => _real.getBool(key);
  @override
  bool containsKey(String key) => _real.containsKey(key);
  @override
  Future<bool> setBool(String key, bool value) => _real.setBool(key, value);
  @override
  String? getString(String key) => _real.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      _real.setString(key, value);
  @override
  Set<String> getKeys() => _real.getKeys();
  @override
  Future<bool> remove(String key) async {
    removed.add(key);
    if (key == refuse && throws) throw StateError('platform channel failed');
    return key == refuse ? false : _real.remove(key);
  }
}

/// The app's preferences are [real], except that the mark of a started reset
/// cannot be removed.
Override resetMarkKeptOverride(SharedPreferences real) =>
    sharedPreferencesProvider.overrideWith(
      (_) async =>
          RefusingRemovePrefs(real, refuse: LocalResetService.resetPendingKey),
    );
