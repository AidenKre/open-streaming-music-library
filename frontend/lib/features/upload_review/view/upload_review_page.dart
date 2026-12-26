import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/features/upload_review/view/review_buttons.dart';
import 'package:frontend/features/upload_review/view/review_compact_body.dart';
import 'package:frontend/features/upload_review/view/review_measures.dart';
import 'package:frontend/features/upload_review/view/review_messages.dart';
import 'package:frontend/features/upload_review/view/review_wide_body.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/upload_review_text.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_header.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/toner_patch.dart';

/// The review of an upload, one file at a time: its picture and tags, which can
/// be changed here, what it may be a copy of, and the buttons that import it.
///
/// The page must be in a tab: the review lives as long as it is open there.
class UploadReviewPage extends ConsumerWidget {
  const UploadReviewPage({super.key, required this.opened});

  final OpenUploadReview opened;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(uploadReviewStateProvider(opened));
    final commands = ref.watch(uploadReviewCommandsProvider(opened));
    return OsmlTextScaleCap(
      child: OsmlLayoutBuilder(
        builder: (context, layout) =>
            PageTemplate(_specOf(context, layout, state, commands)),
      ),
    );
  }

  PageSpec _specOf(
    BuildContext context,
    OsmlLayout layout,
    UploadReviewState state,
    UploadReviewCommands commands,
  ) {
    final isWide = layout.atLeast(.wide);
    final file = state.file;
    final moves = isWide || file == null
        ? const <Button>[]
        : _moves(state, commands);
    final areInFirstLine = _fitFirstLine(moves, context, layout);
    return PageSpec(
      title: PageTitle('Review tags', lineBelow: _lineBelow(state, isWide)),
      tonerPatch: isWide ? const TonerPatch(slide: Size(6, 3)) : null,
      exit: .back,
      refresh: RefreshButton(
        enabled: state.canRefresh,
        onRefresh: () async => commands.pressRefresh(),
      ),
      headerButtons: areInFirstLine ? _narrow(moves) : const [],
      actions: areInFirstLine ? const [] : moves,
      bottomSlot: isWide || file == null
          ? null
          : ReviewImportBar(file, commands),
      // Another file begins at the top of the page.
      listValue: file?.shown.itemUuid,
      body: [
        SliverToBoxAdapter(
          child: ReviewMessages(state, commands, isWide: isWide),
        ),
        PageState(
          status: state.status,
          // The state has no action.
          onAction: (_) {},
          onTryAgain: commands.pressTryAgain,
          slivers: [
            if (file != null)
              SliverToBoxAdapter(child: _body(state, commands, isWide: isWide)),
          ],
        ),
      ],
    );
  }

  Widget _body(
    UploadReviewState state,
    UploadReviewCommands commands, {
    required bool isWide,
  }) => isWide
      // The width of the page, which is less beside the docked queue.
      ? LayoutBuilder(
          builder: (_, room) => ReviewWideBody(
            opened,
            state,
            commands,
            measures: ReviewWideMeasures.of(room.maxWidth),
          ),
        )
      : ReviewCompactBody(opened, state, commands);

  /// The place, the status and the name of the file, on a compact page in two
  /// lines.
  static String? _lineBelow(UploadReviewState state, bool isWide) {
    final (position, file) = (state.positionText, state.file);
    if (position == null || file == null) return null;
    final head = reviewHeadText(position, file.statusText);
    return '$head${isWide ? RowWords.betweenFacts : '\n'}${file.name}';
  }

  /// Whether Back and the bell leave them room.
  static bool _fitFirstLine(
    List<Button> moves,
    BuildContext context,
    OsmlLayout layout,
  ) =>
      moves.isNotEmpty &&
      PageHeader.hasRoomFor(
        moves,
        context,
        layout,
        exit: .back,
        hasBell: PageFrameScope.bellOf(context) != null,
      );

  /// As wide as the least button, so that the two stand as drawn.
  static List<Widget> _narrow(List<Button> moves) => [
    for (final button in moves)
      SizedBox(width: Button.leastSize.width, child: button),
  ];

  static List<Button> _moves(
    UploadReviewState state,
    UploadReviewCommands commands,
  ) => [
    Button.signOnly(
      sign: .back,
      label: 'Previous file',
      enabled: state.canGoBack,
      onTap: commands.pressPrevious,
    ),
    Button.signOnly(
      sign: .forward,
      label: 'Next file',
      enabled: state.canGoOn,
      onTap: commands.pressNext,
    ),
  ];
}
