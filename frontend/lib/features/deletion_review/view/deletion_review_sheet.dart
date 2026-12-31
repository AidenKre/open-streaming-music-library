import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';
import 'package:frontend/features/deletion_review/view/kept_in_view.dart';
import 'package:frontend/features/deletion_review/view/reviewed_track_row.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/deletion_review_text.dart';
import 'package:frontend/ui/common/panel_while_open.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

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

/// The tracks that are about to be deleted from the server, what that means,
/// and, for several, the field for their number.
class DeletionReviewSheet extends ConsumerWidget {
  const DeletionReviewSheet(this.request, {super.key});

  final DeletionRequest request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final review = ref.watch(deletionReviewStateProvider(request));
    final commands = ref.watch(deletionReviewCommandsProvider(request));
    return PopScope(
      canPop: !review.isSending,
      child: OsmlLayoutBuilder(
        builder: (context, layout) => Sheet.sliver(
          name: deletionReviewName,
          width: .medium,
          buttons: _buttons(review, commands),
          aboveButtons: layout.responsive(compact: 40, medium: 30),
          sliver: OsmlTextScaleCap(
            child: SliverMainAxisGroup(
              slivers: [
                SliverToBoxAdapter(child: _Headline(review.count, layout)),
                rowsWithKeptFocus(
                  review.tracks,
                  keyOf: (track) => ValueKey(track.id),
                  rowOf: (track) => ReviewedTrackRow(
                    track,
                    isEnabled: !review.isSending,
                    onRefresh: () => commands.pressRefresh(track.id),
                    onRemove: () => commands.pressRemove(track.id),
                  ),
                ),
                SliverToBoxAdapter(
                  child: _below(context, review, commands, layout),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static List<Widget> _buttons(
    DeletionReviewState review,
    DeletionReviewCommands commands,
  ) => [
    _LeastSize(
      width: 120,
      child: Button(
        label: 'Cancel',
        enabled: !review.isSending,
        // The safe answer has the focus, unless the number is to be typed.
        autofocus: review.status is! LoadingStatus && !review.asksForNumber,
        onTap: commands.pressCancel,
      ),
    ),
    switch (review.status) {
      ErrorStatus(canRetry: false) => null,
      ErrorStatus() => _LeastSize(
        width: 160,
        child: Button(
          label: 'Review again',
          kind: .primary,
          onTap: commands.pressReviewAgain,
        ),
      ),
      _ => _LeastSize(
        width: 213,
        child: Button(
          label: 'Delete permanently',
          kind: .destructive,
          enabled: review.canDelete || review.isSending,
          isBusy: review.isSending,
          onTap: commands.pressDelete,
        ),
      ),
    },
  ].nonNulls.toList();

  /// What stands below the tracks.
  static Widget _below(
    BuildContext context,
    DeletionReviewState review,
    DeletionReviewCommands commands,
    OsmlLayout layout,
  ) => Padding(
    padding: EdgeInsets.only(top: context.osml.space(.md)),
    child: Column(
      crossAxisAlignment: .stretch,
      children: switch (review.status) {
        ErrorStatus(:final message) => [AnnouncedFailure(message)],
        final status => [
          if (status is LoadingStatus)
            StatusLine.running(checkingTracksText(review.count)),
          _Consequences(review.count, layout),
          if (review.problem case final problem?) AnnouncedFailure(problem),
          if (review.asksForNumber) _NumberField(review, commands, layout),
        ],
      },
    ),
  );
}

/// A button with at least the size it has on its own line.
class _LeastSize extends StatelessWidget {
  const _LeastSize({required this.width, required this.child});

  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(minWidth: width, minHeight: 48),
    child: child,
  );
}

class _Headline extends StatelessWidget {
  const _Headline(this.count, this.layout);

  final int count;
  final OsmlLayout layout;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final step = layout.responsive(
      compact: OsmlType.body,
      medium: OsmlType.title,
    );
    return Padding(
      padding: EdgeInsets.only(
        bottom: layout.responsive(compact: 0, medium: 20),
      ),
      child: Text(
        deletionHeadline(count),
        style: osml
            .type(step)
            .copyWith(
              fontWeight: const FontWeight(650),
              color: osml.color(.error),
            ),
      ),
    );
  }
}

/// What a deletion does, and that it stays done.
class _Consequences extends StatelessWidget {
  const _Consequences(this.count, this.layout);

  final int count;
  final OsmlLayout layout;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    Widget line(String text, OsmlType step, OsmlColor ink) =>
        Text(text, style: osml.type(step).copyWith(color: osml.color(ink)));
    return Column(
      crossAxisAlignment: .stretch,
      spacing: osml.space(.xxs),
      children: [
        line(
          removesFromServerText(count),
          layout.responsive(compact: .detail, medium: .body),
          .text,
        ),
        line(notDeleteDownloadText, .detail, .textMuted),
        line(streamsStopText(count), .detail, .textMuted),
        line(cannotBeUndoneText, .detail, .text),
      ],
    );
  }
}

class _NumberField extends StatefulWidget {
  const _NumberField(this.review, this.commands, this.layout);

  final DeletionReviewState review;
  final DeletionReviewCommands commands;
  final OsmlLayout layout;

  @override
  State<_NumberField> createState() => _NumberFieldState();
}

class _NumberFieldState extends State<_NumberField> {
  /// Has the focus as soon as the field is there, also where Cancel had it
  /// before: an autofocus would leave it there.
  final _focus = FocusNode()..requestFocus();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final _NumberField(:review, :commands, :layout) = widget;
    final error = review.isNumberWrong ? wrongNumberText(review.count) : null;
    return Padding(
      padding: EdgeInsets.only(top: layout.responsive(compact: 4, medium: 10)),
      child: Align(
        alignment: .centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: KeptInView(
            error,
            child: TextField(
              label: typeToConfirmText(review.count),
              text: review.typedNumber,
              onChanged: commands.typeNumber,
              error: error,
              enabled: !review.isSending,
              keyboard: .number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              focusNode: _focus,
            ),
          ),
        ),
      ),
    );
  }
}
