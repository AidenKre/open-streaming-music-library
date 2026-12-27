import 'package:frontend/models/count_text.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:riverpod/riverpod.dart';

/// What logging out would drop (the new local token orphans the unsent
/// uploads and deletions on this device, kept ones of an ended sign-in
/// included). Each count is null when it could not be read: unknown is not
/// zero.
class LogoutLosses {
  const LogoutLosses({
    required this.unsentUploads,
    required this.reviewDrafts,
    required this.unsentReviews,
    required this.unsentCancels,
    required this.unsentDeletions,
    required this.unconfirmedDeletions,
  });

  /// Nothing could be read.
  static const unknown = LogoutLosses(
    unsentUploads: null,
    reviewDrafts: null,
    unsentReviews: null,
    unsentCancels: null,
    unsentDeletions: null,
    unconfirmedDeletions: null,
  );

  final int? unsentUploads;
  final int? reviewDrafts;
  final int? unsentReviews;
  final int? unsentCancels;
  final int? unsentDeletions;
  final int? unconfirmedDeletions;

  /// Shown last when any count could not be read.
  static const uncountedSummary = 'Some unsent changes could not be counted.';

  List<int?> get _all => [
    unsentUploads,
    reviewDrafts,
    unsentReviews,
    unsentCancels,
    unsentDeletions,
    unconfirmedDeletions,
  ];

  /// True only when every count was read and is exactly 0.
  bool get isEmpty => _all.every((c) => c == 0);

  /// One short line per non-zero known count, then the
  /// uncounted line once if any count is unknown.
  List<String> get lines {
    final out = <String>[];
    void add(int? n, String one, String many) {
      if (n != null && n > 0) out.add(countText(n, one, many));
    }

    add(
      unsentUploads,
      "1 upload that didn't finish",
      "uploads that didn't finish",
    );
    if (reviewDrafts case final n? when n > 0) {
      out.add('Tags typed for ${countText(n, '1 upload', 'uploads')}');
    }
    add(
      unsentReviews,
      '1 upload confirmed in Review, not yet answered',
      'uploads confirmed in Review, not yet answered',
    );
    add(unsentCancels, '1 upload being cancelled', 'uploads being cancelled');
    add(unsentDeletions, '1 track deletion', 'track deletions');
    add(
      unconfirmedDeletions,
      "1 track deletion the server hasn't confirmed",
      "track deletions the server hasn't confirmed",
    );
    if (_all.any((c) => c == null)) out.add(uncountedSummary);
    return out;
  }
}

/// Counts [LogoutLosses] by reusing the Disconnect reporters' rules.
class LogoutLossCounter {
  LogoutLossCounter({
    required UploadLossReporter uploads,
    required DeleteJobsLossReporter deletions,
  }) : _uploads = uploads,
       _deletions = deletions;

  final UploadLossReporter _uploads;
  final DeleteJobsLossReporter _deletions;

  /// Never throws; a category that cannot be read is null.
  Future<LogoutLosses> count() async {
    // Null `up` = unreadable; no binding reads as all zero.
    UploadLossCounts? up;
    ({int neverSent, int maybeReceived})? del;
    try {
      up =
          await _uploads.counts() ??
          const UploadLossCounts(
            unsent: 0,
            reviewDrafts: 0,
            unsentReviews: 0,
            unsentCancels: 0,
          );
    } catch (_) {}
    try {
      del = await _deletions.pendingCounts();
    } catch (_) {}
    return LogoutLosses(
      unsentUploads: up?.unsent,
      unsentDeletions: del?.neverSent,
      reviewDrafts: up?.reviewDrafts,
      unsentReviews: up?.unsentReviews,
      unsentCancels: up?.unsentCancels,
      unconfirmedDeletions: del?.maybeReceived,
    );
  }
}

final logoutLossCounterProvider = Provider<LogoutLossCounter>((ref) {
  return LogoutLossCounter(
    uploads: UploadLossReporter(
      intents: ref.read(uploadIntentStoreProvider),
      binding: ref.read(serverBindingRepositoryProvider),
    ),
    deletions: DeleteJobsLossReporter(
      submissions: ref.read(durableSubmissionProvider),
      binding: ref.read(serverBindingRepositoryProvider),
    ),
  );
});
