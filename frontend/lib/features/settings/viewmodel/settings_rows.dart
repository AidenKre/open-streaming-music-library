import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/services/library_tools.dart';
import 'package:riverpod/riverpod.dart';

/// Every row of each section in display order, also those not available.
final settingsRowsProvider =
    Provider.autoDispose<Map<SettingsSection, List<SettingsRow>>>((ref) {
      final contributed = ref.watch(contributedSettingsRowsProvider);
      return Map.unmodifiable({
        for (final section in SettingsSection.values)
          section: _rowsOf(ref, section, contributed[section] ?? const []),
      });
    });

/// The page's own rows of [section] with the [contributed] ones in their place.
List<SettingsRow> _rowsOf(
  Ref ref,
  SettingsSection section,
  List<SettingsRow> contributed,
) => switch (section) {
  SettingsSection.libraryTools => [
    for (final tool in ref.watch(libraryToolsProvider))
      LinkRow(
        id: 'libraryTool.${tool.name}',
        title: tool.label,
        destination: tool.destination,
      ),
    ...contributed,
  ],
  SettingsSection.playback ||
  SettingsSection.downloads ||
  SettingsSection.home ||
  SettingsSection.appearance ||
  SettingsSection.syncAndStorage ||
  SettingsSection.serverAndAccount ||
  SettingsSection.about => contributed,
};
