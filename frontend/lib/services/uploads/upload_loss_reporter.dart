// What Disconnect and Log out would drop from the upload intents. Model
// code: nothing from ui/.
import 'package:frontend/models/count_text.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_review.dart' show decodeDraft;

/// What one sign-in holds in the upload intents that Disconnect or Log out
/// would drop; see [UploadLossReporter.counts].
class UploadLossCounts {
  const UploadLossCounts({
    required this.unsent,
    required this.reviewDrafts,
    required this.unsentReviews,
    required this.unsentCancels,
  });

  /// Files whose bytes the server doesn't have yet (the Disconnect rule).
  final int unsent;

  /// Reviewable rows with a typed, unconfirmed tag draft.
  final int reviewDrafts;

  /// Reviews confirmed here that the server hasn't answered.
  final int unsentReviews;

  /// Cancels the server hasn't answered.
  final int unsentCancels;
}

/// The lines of a confirmation for what only this device holds of its uploads,
/// beside the files not yet sent. A count that is null or 0 has no line.
List<String> reviewAndCancelLossLines({
  required int? reviewDrafts,
  required int? unsentReviews,
  required int? unsentCancels,
}) => [
  if (reviewDrafts != null && reviewDrafts > 0)
    'Tags typed for ${countText(reviewDrafts, '1 upload', 'uploads')}',
  if (unsentReviews != null && unsentReviews > 0)
    countText(
      unsentReviews,
      '1 upload confirmed in Review, not yet answered',
      'uploads confirmed in Review, not yet answered',
    ),
  if (unsentCancels != null && unsentCancels > 0)
    countText(
      unsentCancels,
      '1 upload being cancelled',
      'uploads being cancelled',
    ),
];

/// The Disconnect confirmation's upload lines, over the rows on this device
/// (kept ones of an ended sign-in included): the files whose bytes the server
/// doesn't have yet, and [reviewAndCancelLossLines]. [counts] is the one read
/// of the intents, which Log out reuses.
class UploadLossReporter implements LossReporter {
  UploadLossReporter({
    required UploadIntentStore intents,
    required ServerBindingRepository binding,
  }) : _intents = intents,
       _binding = binding;

  final UploadIntentStore _intents;
  final ServerBindingRepository _binding;

  /// The counts of every row on this device while a binding exists (rows kept
  /// by an ended sign-in included), or null with no binding. Throws when the
  /// binding or its intents cannot be read.
  Future<UploadLossCounts?> counts() async {
    final token = (await _binding.current())?.localBindingId;
    if (token == null) return null;
    final read = await _intents.lossCounts();
    return UploadLossCounts(
      unsent: read.unsent,
      reviewDrafts: read.drafts
          .where((json) => decodeDraft(json).isNotEmpty)
          .length,
      unsentReviews: read.unsentReviews,
      unsentCancels: read.unsentCancels,
    );
  }

  @override
  Future<List<String>> pendingLosses() async {
    final c = await counts();
    if (c == null) return const [];
    return [
      if (c.unsent > 0)
        countText(c.unsent, '1 upload not yet sent', 'uploads not yet sent'),
      ...reviewAndCancelLossLines(
        reviewDrafts: c.reviewDrafts,
        unsentReviews: c.unsentReviews,
        unsentCancels: c.unsentCancels,
      ),
    ];
  }
}
