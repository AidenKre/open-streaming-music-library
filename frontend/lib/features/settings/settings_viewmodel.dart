import 'package:frontend/features/settings/viewmodel/settings_row.dart';
import 'package:riverpod/riverpod.dart';

export 'package:frontend/features/settings/viewmodel/settings_row.dart';
export 'package:frontend/features/settings/viewmodel/settings_state.dart';
export 'package:frontend/features/settings/viewmodel/settings_view_model.dart'
    show SettingsCommands, settingsCommandsProvider, settingsStateProvider;
export 'package:frontend/features/settings/viewmodel/sync_storage_state.dart';
export 'package:frontend/features/settings/viewmodel/sync_storage_view_model.dart'
    show
        SyncStorageCommands,
        syncStorageCommandsProvider,
        syncStorageStateProvider;

/// The rows that other features add to the page, in order. The app overrides
/// it with the rows of every feature that has some.
final contributedSettingsRowsProvider =
    Provider.autoDispose<Map<SettingsSection, List<SettingsRow>>>(
      (ref) => const {},
    );
