import 'package:frontend/features/uploads/viewmodel/upload_storage.dart';
import 'package:frontend/features/uploads/viewmodel/upload_storage_state.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/services/uploads/ignored_files.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of the uploads. The view models of the Uploads page
/// watch it alone, so that no change reaches them while the page is not drawn
/// (see `keepWhileOpen`).
typedef UploadsReading = ({
  /// Null until the uploads were read.
  UploadsOverview? overview,

  /// The rows of the list by group. Null without a sign-in.
  AsyncValue<Map<UploadGroup, int>?> counts,

  /// Whether something the list needs could not be read.
  bool isUnreadable,

  /// Null while unknown.
  String? usageText,

  /// Null while it has no line.
  UploadStorageState? storage,

  /// By upload, where it is known.
  Map<String, int> ignoredFiles,
});

final uploadsReadingProvider = Provider.autoDispose<UploadsReading>(
  (ref) => (
    overview: ref.watch(uploadsOverviewProvider),
    counts: ref.watch(uploadStateCountsProvider),
    isUnreadable: [
      ref.watch(uploadStateCountsProvider),
      ref.watch(uploadRunCountsProvider),
    ].any((read) => read.hasError && !read.hasValue),
    usageText: usageLineText(ref.watch(uploadUsageProvider)),
    storage: uploadStorageOf(ref.watch(uploadUsageProvider)),
    ignoredFiles: ref.watch(ignoredFilesProvider),
  ),
);
