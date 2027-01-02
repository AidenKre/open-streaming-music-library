import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/settings/settings_section.dart';

final connectionSettings = SettingsSection(
  id: 'connection',
  title: 'Connection',
  rows: [
    SettingsRow(
      isAvailable: sessionIsLiveProvider,
      build: (_) => const _LogOutRow(),
    ),
    SettingsRow(
      isAvailable: sessionIsLiveProvider,
      build: (_) => const _DisconnectRow(),
    ),
  ],
);

/// Disconnect (and the Sync & storage rows) are offered only inside a live
/// session.
final sessionIsLiveProvider = Provider<bool>(
  (ref) => ref.watch(sessionControlsProvider).phase == SessionPhase.live,
);

/// Signs out but keeps every local store. It asks first only when
/// unsent work would be dropped.
class _LogOutRow extends ConsumerWidget {
  const _LogOutRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: const Icon(Icons.person_off_outlined),
      title: const Text('Log out'),
      subtitle: const Text(
        'Log out of this account; downloads and library stay on this device',
      ),
      onTap: () => unawaited(ref.read(sessionControlsProvider).logout()),
    );
  }
}

/// Asks before it wipes this device.
class _DisconnectRow extends ConsumerWidget {
  const _DisconnectRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: const Icon(Icons.logout),
      title: const Text('Disconnect'),
      subtitle: const Text(
        'Reset this device and return to the server address screen',
      ),
      onTap: () => unawaited(ref.read(sessionControlsProvider).disconnect()),
    );
  }
}
