import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';

/// The rows that features add to the Settings page: for each section those of
/// every feature that has some, in display order.
final Override settingsRowsOverride = contributedSettingsRowsProvider
    .overrideWith(
      (ref) => {
        SettingsSection.downloads: ref.watch(downloadsSettingsRowsProvider),
        SettingsSection.syncAndStorage: [
          ...ref.watch(authResetRowsProvider),
          ref.watch(notificationsSettingsRowProvider),
        ],
        SettingsSection.serverAndAccount: ref.watch(authServerRowsProvider),
        SettingsSection.about: const [
          LinkRow(
            id: 'licences',
            title: 'Licences',
            keywords: ['licenses', 'fonts', 'open source'],
            destination: OpenLicences(),
          ),
        ],
      },
    );
