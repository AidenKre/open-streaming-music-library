import 'package:flutter/material.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/duplicates/duplicates_review.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/lastfm/lastfm_service.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/settings/settings_section.dart';

final libraryToolsSettings = SettingsSection(
  id: 'library_tools',
  title: 'Library tools',
  rows: [
    SettingsRow(build: (_) => const _ConversionsRow()),
    SettingsRow(
      // Available whenever the block is present, even with server_delete off,
      // so the page can say deletion is turned off.
      isAvailable: libraryToolsAdvertisedProvider,
      build: (_) => const _ManageLibraryRow(),
    ),
    SettingsRow(
      // Shown only when the server offers the duplicate review.
      isAvailable: duplicateReviewAdvertisedProvider,
      build: (_) => const _PossibleDuplicatesRow(),
    ),
    SettingsRow(
      isAvailable: lastfmIntegrationsEntryProvider,
      build: (_) => const _IntegrationsRow(),
    ),
  ],
);

class _ConversionsRow extends StatelessWidget {
  const _ConversionsRow();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.transform),
      title: const Text('Conversions'),
      subtitle: const Text('Master-format conversion jobs'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => openSession(context, SessionDestination.conversions),
    );
  }
}

class _ManageLibraryRow extends StatelessWidget {
  const _ManageLibraryRow();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.delete_sweep_outlined),
      title: const Text('Manage library'),
      subtitle: const Text('Select tracks and delete them from the server'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => openSession(context, SessionDestination.manageLibrary),
    );
  }
}

class _PossibleDuplicatesRow extends StatelessWidget {
  const _PossibleDuplicatesRow();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.content_copy_outlined),
      title: const Text('Possible duplicates'),
      subtitle: const Text('Review tracks that may be the same recording'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => askForDestination(context, const OpenDuplicates()),
    );
  }
}

class _IntegrationsRow extends StatelessWidget {
  const _IntegrationsRow();

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.extension_outlined),
    title: const Text('Integrations'),
    subtitle: const Text('Last.fm scrobbling'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => openSession(context, SessionDestination.integrations),
  );
}
