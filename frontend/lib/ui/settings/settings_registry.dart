import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/ui/settings/about_settings.dart';
import 'package:frontend/ui/settings/connection_settings.dart';
import 'package:frontend/ui/settings/downloads_settings.dart';
import 'package:frontend/ui/settings/home_settings.dart';
import 'package:frontend/ui/settings/library_tools_settings.dart';
import 'package:frontend/ui/settings/playback_settings.dart';
import 'package:frontend/ui/settings/settings_section.dart';
import 'package:frontend/ui/settings/sync_storage_settings.dart';

export 'package:frontend/ui/settings/settings_section.dart';

/// Everything on the Settings page, in display order.
final settingsSectionsProvider = Provider<List<SettingsSection>>(
  (ref) => [
    playbackSettings,
    downloadsSettings,
    notificationSettings,
    homeSettings,
    libraryToolsSettings,
    syncStorageSettings(ref.watch(diagnosticsRowsProvider)),
    connectionSettings,
    aboutSettings,
  ],
);
