import 'package:collection/collection.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/providers/providers.dart'
    show serverBindingRepositoryProvider;
import 'package:frontend/services/download_providers.dart'
    show downloadedStatsProvider;
import 'package:frontend/services/duplicates/duplicates_review.dart';
import 'package:frontend/services/duplicates/possible_duplicates_count.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart'
    show uploadStateCountsProvider;
import 'package:riverpod/riverpod.dart';

bool _isOffered(Ref ref, LibraryTool tool) => switch (tool) {
  LibraryTool.manageLibrary => ref.watch(libraryToolsAdvertisedProvider),
  LibraryTool.possibleDuplicates => ref.watch(
    duplicateReviewAdvertisedProvider,
  ),
  LibraryTool.uploads => ref.watch(uploadsAdvertisedProvider),
  LibraryTool.conversions ||
  LibraryTool.downloads ||
  LibraryTool.listeningStats => true,
};

/// The tools offered now, in the order of [LibraryTool]. One the server does
/// not advertise is absent.
final libraryToolsProvider = Provider<List<LibraryTool>>(
  (ref) => List.unmodifiable([
    for (final tool in LibraryTool.values)
      if (_isOffered(ref, tool)) tool,
  ]),
);

/// How many uploads this device lists; null without a server binding.
final _uploadCountProvider = FutureProvider<int?>((ref) async {
  final groups = await ref.watch(uploadStateCountsProvider.future);
  if (groups.isEmpty) {
    // Also the answer without a binding, where nothing is known.
    final binding = await ref.read(serverBindingRepositoryProvider).current();
    if (binding == null) return null;
  }
  return groups.values.sum;
});

/// The tools among Home's shortcuts, in their order.
const _homeTools = [
  LibraryTool.uploads,
  LibraryTool.possibleDuplicates,
  LibraryTool.listeningStats,
];

int? _countOf(Ref ref, LibraryTool tool) => switch (tool) {
  LibraryTool.uploads => ref.watch(_uploadCountProvider).value,
  LibraryTool.possibleDuplicates =>
    ref.watch(possibleDuplicatesCountProvider).value,
  LibraryTool.conversions ||
  LibraryTool.manageLibrary ||
  LibraryTool.downloads ||
  LibraryTool.listeningStats => null,
};

/// Home's shortcuts, in their order. One whose tool is not offered or whose
/// count is 0 is absent.
final homeShortcutsProvider = Provider<List<HomeShortcut>>((ref) {
  final offered = ref.watch(libraryToolsProvider);
  final shortcuts = [
    HomeShortcut(
      label: 'Downloaded',
      count: ref.watch(
        downloadedStatsProvider.select((s) => s.value?.trackCount),
      ),
      destination: const OpenLibrary(downloadedOnly: true),
    ),
    for (final tool in _homeTools)
      if (offered.contains(tool))
        HomeShortcut(
          label: tool.label,
          count: _countOf(ref, tool),
          destination: tool.destination,
        ),
  ];
  return List.unmodifiable(shortcuts.where((s) => s.count != 0));
});
