import 'package:flutter/material.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/settings/settings_section.dart';

final aboutSettings = SettingsSection(
  id: 'about',
  title: 'About',
  rows: [SettingsRow(build: (_) => const _LicencesRow())],
);

class _LicencesRow extends StatelessWidget {
  const _LicencesRow();

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.description_outlined),
    title: const Text('Licences'),
    subtitle: const Text('Of the typefaces and packages in the app'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => openSession(context, SessionDestination.licences),
  );
}
