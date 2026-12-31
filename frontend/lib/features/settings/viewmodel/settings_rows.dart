import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/viewmodel/appearance_rows.dart';
import 'package:frontend/features/settings/viewmodel/sync_and_storage_rows.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/services/library_tools.dart';
import 'package:riverpod/riverpod.dart';

/// The rows of each section in display order.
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
        keywords: _searchWordsOf(tool),
        destination: tool.destination,
      ),
    ...contributed,
  ],
  SettingsSection.appearance => [
    ...contributed,
    ...ref.watch(appearanceRowsProvider),
  ],
  SettingsSection.syncAndStorage => ref.watch(syncAndStorageRowsProvider),
  SettingsSection.playback ||
  SettingsSection.downloads ||
  SettingsSection.home ||
  SettingsSection.serverAndAccount ||
  SettingsSection.about => contributed,
};

List<String> _searchWordsOf(LibraryTool tool) => switch (tool) {
  LibraryTool.conversions => const ['convert', 'format'],
  LibraryTool.manageLibrary => const ['delete', 'remove'],
  LibraryTool.uploads => const ['import', 'add music'],
  LibraryTool.listeningStats => const ['statistics', 'plays'],
  LibraryTool.possibleDuplicates || LibraryTool.downloads => const [],
};
