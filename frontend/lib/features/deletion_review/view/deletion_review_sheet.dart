import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/ui/common/panel_while_open.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_route.dart';

/// Opens the review of [request] over the page. It closes when its state does,
/// and cannot be closed while the deletion is being sent.
void Function(BuildContext context, WidgetRef ref) openDeletionReview(
  DeletionRequest request,
) =>
    (context, ref) => openPanelWhile(
      context,
      ref,
      state: deletionReviewStateProvider(request),
      isOpen: (review) => review.isOpen,
      route: () => PanelRoute(
        area: PageFrameScope.panelAreaOf(context),
        builder: (_) => DeletionReviewSheet(request),
      ),
      onDismissed: () =>
          ref.read(deletionReviewCommandsProvider(request)).pressCancel(),
    );

class DeletionReviewSheet extends ConsumerWidget {
  const DeletionReviewSheet(this.request, {super.key});

  final DeletionRequest request;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
