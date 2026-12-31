import 'dart:async';

import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/features/auth/viewmodel/auth_view_model.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/session/server_name.dart';
import 'package:riverpod/riverpod.dart';

/// The rows of Server & account: which server this device is signed in to, and
/// the ways to leave it.
final authServerRowsProvider = Provider.autoDispose<List<SettingsRow>>(
  (ref) => [
    ServerRow(
      id: 'serverAndAccount.server',
      title: 'Server',
      keywords: const ['address', 'online', 'offline'],
      address: serverNameOf(ref.watch(apiClientProvider).baseUrl),
      isOnline: !ref.watch(offlineModeProvider),
    ),
    ActionRow(
      id: 'serverAndAccount.signOut',
      title: 'Sign out',
      keywords: const ['log out'],
      onPressed: () => unawaited(ref.read(authCommandsProvider).logOut()),
    ),
    ActionRow(
      id: 'serverAndAccount.disconnect',
      title: 'Disconnect',
      keywords: const ['reset'],
      onPressed: () => unawaited(ref.read(authCommandsProvider).disconnect()),
    ),
  ],
);

/// The Reset row of Sync & storage, there only while nothing but a reset of
/// this device brings it in step with the server.
final authResetRowsProvider = Provider.autoDispose<List<SettingsRow>>((ref) {
  final needsReset = ref.watch(
    syncLineProvider.select((line) => line.needsReset),
  );
  return [
    if (needsReset)
      ActionRow(
        id: 'syncAndStorage.reset',
        title: 'Reset',
        subtitle: 'Deletes the data on this device',
        label: 'Reset',
        keywords: const ['disconnect', 'backup', 'restored'],
        onPressed: () => unawaited(ref.read(authCommandsProvider).disconnect()),
      ),
  ];
});
