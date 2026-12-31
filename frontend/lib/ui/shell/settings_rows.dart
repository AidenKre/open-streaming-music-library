import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';

/// The rows that features add to the Settings page: for each section those of
/// every feature that has some, in display order.
final Override settingsRowsOverride = contributedSettingsRowsProvider
    .overrideWith(
      (ref) => {
        SettingsSection.downloads: ref.watch(downloadsSettingsRowsProvider),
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
