import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/ui/manage_library/deletion_review_controller.dart';
import 'package:frontend/ui/manage_library/deletion_review_sheet.dart';
import 'package:frontend/ui/selection/track_selection_controller.dart';

/// A review of just [request]'s tracks, alive as long as its sheet.
void openDeletionReview(
  BuildContext context,
  WidgetRef ref,
  DeletionRequest request,
) {
  final selection = ref.read(trackSelectionControllerFactoryProvider)();
  for (final track in request.tracks) {
    selection.select(track.uuid, baseRevision: track.baseRevision);
  }
  final review = ref.read(deletionReviewControllerFactoryProvider)(selection);
  unawaited(review.requestPreview());
  unawaited(
    showDeletionReview(context, review, details: request.details).whenComplete(
      () {
        review.dispose();
        selection.dispose();
      },
    ),
  );
}
