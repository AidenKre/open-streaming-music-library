import 'dart:async';

import 'package:collection/collection.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:riverpod/riverpod.dart';

/// The open pairs of [summary]'s three bands together; null when one of the
/// counts is not known.
int? openPairCount(DuplicateSummaryDto summary) {
  final counts = [
    summary.exact.open,
    summary.strong.open,
    summary.possible.open,
  ];
  return counts.contains(null) ? null : counts.nonNulls.sum;
}

/// How many possible duplicates are open on the server; null while that is
/// not known: before the first answer, offline and after a failed read.
///
/// Asks only while it is watched and the server itself, not the cache, offers
/// the review. A number stands while it is read again after a library sync.
final possibleDuplicatesCountProvider = FutureProvider.autoDispose<int?>((ref) {
  final offered = ref.watch(
    libraryToolsFeatureProvider.select(
      (feature) => featureForNetwork(feature.value)?.duplicateReview ?? false,
    ),
  );
  if (!offered || ref.watch(offlineModeProvider)) return null;
  ref.listen(
    trackSyncProvider.select((sync) => sync.value?.librarySyncing ?? false),
    (_, syncing) {
      if (!syncing) ref.invalidateSelf();
    },
  );
  // Ends a wait for the server check that nobody needs any more.
  final abandoned = Completer<void>();
  ref.onDispose(abandoned.complete);
  return _read(ref.watch(duplicateSummaryApiProvider), abandoned.future);
});

Future<int?> _read(DuplicateSummaryApi api, Future<void> abandoned) async {
  try {
    return openPairCount(await api.duplicateSummary(abortTrigger: abandoned));
  } catch (_) {
    return null;
  }
}
