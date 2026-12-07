import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/settings_service.dart';

import 'test_offline.dart';

/// A [ProviderContainer] with exactly the overrides the test names: each
/// argument that is given adds its own override and each that is null adds
/// none (so [offline] null keeps the product's own provider, not `false`).
/// [overrides] go last, for anything the named arguments do not cover (a
/// throwing or custom settings notifier, a scripted provider). Giving the
/// same provider twice is the caller's mistake; nothing is applied twice
/// here.
///
/// The container is disposed at the end of the case, by the teardown
/// registered at the call: so a database the test made earlier is closed
/// after it. A test that disposes the container itself, or asserts on what
/// its disposal does, passes `disposeAtEnd: false` and owns the disposal.
ProviderContainer testContainer({
  AppDatabase? db,
  ApiClient? api,
  ServerBindingGate? gate,
  bool? offline,
  Clock? clock,
  AppSettings? settings,
  Credentials? credentials,
  String? sessionUrl,
  List<Override> overrides = const [],
  bool disposeAtEnd = true,
}) {
  final container = ProviderContainer(
    overrides: [
      if (db != null) databaseProvider.overrideWithValue(db),
      if (api != null) apiClientProvider.overrideWithValue(api),
      if (gate != null) serverBindingGateProvider.overrideWithValue(gate),
      if (offline != null)
        offlineModeProvider.overrideWith(() => TestOffline(offline)),
      if (clock != null) clockProvider.overrideWithValue(clock),
      if (settings != null)
        settingsProvider.overrideWith(() => _FixedSettings(settings)),
      if (credentials != null)
        credentialsProvider.overrideWithValue(credentials),
      if (sessionUrl != null) sessionUrlProvider.overrideWithValue(sessionUrl),
      ...overrides,
    ],
  );
  if (disposeAtEnd) addTearDown(container.dispose);
  return container;
}

/// Riverpod 3 pauses an unlistened provider: listen, then await. The
/// listener lives until the container is disposed.
Future<T> readTestProvider<T>(
  ProviderContainer container,
  FutureProvider<T> provider,
) {
  container.listen(provider, (_, _) {});
  return container.read(provider.future);
}

/// The settings notifier whose `build` answers [value] and reads nothing.
class _FixedSettings extends SettingsNotifier {
  _FixedSettings(this.value);
  final AppSettings value;

  @override
  Future<AppSettings> build() async => value;
}
