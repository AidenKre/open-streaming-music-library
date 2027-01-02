import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/session_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_database.dart';

/// The session's two API clients, both prebuilt by the caller: the signed-in
/// one and the one a connect or log-in builds for a URL. A scope that must
/// reach the real authenticated client (one built from the session URL and
/// credentials) does not use this.
List<Override> sessionApiOverrides({
  required ApiClient authenticated,
  required ApiClient Function(String url) unauthenticated,
}) => [
  apiClientProvider.overrideWithValue(authenticated),
  unauthenticatedApiClientProvider.overrideWithValue(unauthenticated),
];

/// The session scope's parts the caller supplies: each that is given adds
/// its override and each that is null adds none. The participant lists are
/// nullable so that an explicitly empty list still replaces the product's
/// registry.
List<Override> sessionOverrides({
  AppDatabase? db,
  ServerBindingGate? gate,
  Credentials? credentials,
  CredentialStore? store,
  List<Quiescable>? quiescables,
  List<LocalResettable>? resettables,
  Future<void> Function()? onSessionChanged,
}) => [
  if (db != null) databaseProvider.overrideWithValue(db),
  if (gate != null) serverBindingGateProvider.overrideWithValue(gate),
  if (credentials != null) credentialsProvider.overrideWithValue(credentials),
  if (store != null) credentialStoreProvider.overrideWithValue(store),
  if (quiescables != null)
    localQuiescablesProvider.overrideWithValue(quiescables),
  if (resettables != null)
    localResettablesProvider.overrideWithValue(resettables),
  if (onSessionChanged != null)
    onSessionChangedProvider.overrideWithValue(onSessionChanged),
];

/// The preferences wipe band, standing in for the real one: removes every
/// key, or with [keepMarker] every key but the reset marker, then throws
/// [errorAfterClear] when it is given.
class ClearPrefsWipe implements LocalResettable {
  ClearPrefsWipe({required this.keepMarker, this.errorAfterClear});
  final bool keepMarker;
  final Object? errorAfterClear;

  @override
  Future<void> resetLocalState() async {
    final prefs = await SharedPreferences.getInstance();
    if (keepMarker) {
      for (final k in prefs.getKeys().toList()) {
        if (k != LocalResetService.resetPendingKey) await prefs.remove(k);
      }
    } else {
      await prefs.clear();
    }
    final error = errorAfterClear;
    if (error != null) Error.throwWithStackTrace(error, StackTrace.current);
  }
}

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

/// A database (its own, in memory) whose wipe throws [error]. Its closing is
/// registered when it is made, so a scope made after it, and disposed at
/// the end of the case, is disposed first.
class FailingDbWipe extends AppDatabase {
  FailingDbWipe(this.error) : super(memoryExecutor()) {
    addTearDown(close);
  }
  final Object error;

  @override
  Future<void> resetLocalState() async =>
      Error.throwWithStackTrace(error, StackTrace.current);
}

/// A stopping participant that records `quiesce:<name>` in [log] before it
/// awaits [onQuiesce], so failures and held work keep the registry's order.
class RecordingQuiescable implements Quiescable {
  RecordingQuiescable(this.name, this.log, {this.onQuiesce});
  final String name;
  final List<String> log;
  final Future<void> Function()? onQuiesce;

  @override
  String get quiesceName => name;

  @override
  Future<void> quiesce() async {
    log.add('quiesce:$name');
    await onQuiesce?.call();
  }
}

/// A wipe participant that records `wipe:<name>` in [log]
/// before it awaits [onReset].
class RecordingWipe implements LocalResettable {
  RecordingWipe(this.name, this.log, {this.onReset});
  final String name;
  final List<String> log;
  final Future<void> Function()? onReset;

  @override
  Future<void> resetLocalState() async {
    log.add('wipe:$name');
    await onReset?.call();
  }
}
