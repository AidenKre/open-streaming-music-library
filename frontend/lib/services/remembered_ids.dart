import 'package:frontend/providers/providers.dart';
import 'package:riverpod/riverpod.dart';

/// Ids of what the person dismissed, kept on this device so that it stays
/// dismissed after a restart. The local reset removes every SharedPreferences
/// key, so a new binding starts with none.
class RememberedIds {
  RememberedIds(this._ref, this._key);

  final Ref _ref;
  final String _key;

  Future<Set<String>> read() async {
    final prefs = await _ref.read(sharedPreferencesProvider.future);
    return {...?prefs.getStringList(_key)};
  }

  /// Throws when it was not saved.
  Future<void> add(String id) async {
    final prefs = await _ref.read(sharedPreferencesProvider.future);
    // Nothing is awaited between the read and the write, so that of two ids
    // added at once neither is lost.
    final ids = {...?prefs.getStringList(_key), id};
    if (!await prefs.setStringList(_key, [...ids])) {
      throw StateError('not saved');
    }
  }
}
