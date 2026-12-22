import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/settings/settings_section.dart';
import 'package:frontend/ui/widgets/reset_confirm_sheet.dart';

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
      onTap: () => unawaited(
        logOutAfterWarning(context, ref.read(sessionControlsProvider)),
      ),
    );
  }
}

class _DisconnectRow extends ConsumerStatefulWidget {
  const _DisconnectRow();

  @override
  ConsumerState<_DisconnectRow> createState() => _DisconnectRowState();
}

class _DisconnectRowState extends ConsumerState<_DisconnectRow> {
  /// One sheet at a time: a second tap while the losses are read or the
  /// sheet is open does nothing.
  bool _asking = false;

  Future<void> _disconnect() async {
    if (_asking) return;
    _asking = true;
    try {
      final session = ref.read(sessionControlsProvider);
      final losses = await session.pendingLossSummaries();
      if (!mounted) return;
      final confirmed = await showDisconnectConfirmSheet(
        context,
        losses: losses,
      );
      if (!confirmed || !mounted) return;
      // Success ends the session: the session host and every session
      // route go with it. A partial reset is shown honestly first.
      unawaited(session.disconnect());
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.logout),
      title: const Text('Disconnect'),
      subtitle: const Text(
        'Reset this device and return to the server address screen',
      ),
      onTap: _disconnect,
    );
  }
}
