import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/view/upload_job_status.dart';
import 'package:frontend/features/uploads/view/uploads_measures.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/reason_line.dart';
import 'package:frontend/ui/design/shimmer.dart';

/// The files of one unpacked ZIP, each with its status and, where it is ready,
/// Review tags.
class UploadChildrenPage extends ConsumerStatefulWidget {
  const UploadChildrenPage(this.opened, {super.key});

  final OpenUploadChildren opened;

  @override
  ConsumerState<UploadChildrenPage> createState() => _UploadChildrenPageState();
}

class _UploadChildrenPageState extends ConsumerState<UploadChildrenPage> {
  /// How many rows before its end the list asks for the next server page.
  static const _nearEnd = 20;

  bool _wasCovered = false;

  /// What lies over all of a page, such as the review, stops its tickers and
  /// leaves it in view. Another tab or page does not, and is an arrival of the
  /// page when it goes.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isCovered =
        !TickerMode.valuesOf(context).enabled &&
        PageFrameScope.isInViewOf(context);
    final isBack = _wasCovered && !isCovered;
    _wasCovered = isCovered;
    if (isBack) {
      scheduleMicrotask(() {
        if (mounted) _commands.onShownAgain();
      });
    }
  }

  UploadChildrenCommands get _commands =>
      ref.read(uploadChildrenCommandsProvider(widget.opened));

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(uploadChildrenStateProvider(widget.opened));
    final commands = ref.watch(uploadChildrenCommandsProvider(widget.opened));
    return OsmlLayoutBuilder(
      builder: (_, layout) => LayoutBuilder(
        builder: (_, room) => PageTemplate(
          PageSpec(
            title: PageTitle(
              state.archiveName ?? 'ZIP file',
              lineBelow: state.countsText,
            ),
            exit: .back,
            awaitsList: state.status is! ReadyStatus,
            body: [
              PageState(
                status: state.status,
                loading: LoadingLook(shape: .rows, sentence: state.offReason),
                // The state has no action.
                onAction: (_) {},
                onTryAgain: commands.pressTryAgain,
                slivers: _listOf(
                  state,
                  UploadsMeasures.of(layout, width: room.maxWidth),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _listOf(UploadChildrenState state, UploadsMeasures measures) {
    final files = state.files;
    final next = state.nextPage;
    final sides = EdgeInsets.only(left: measures.left, right: measures.right);
    final above = EdgeInsets.only(top: measures.aboveFiles);
    return [
      if (state.offReason case final reason?)
        SliverPadding(
          padding: sides,
          sliver: SliverToBoxAdapter(child: ReasonLine(reason)),
        ),
      SliverPadding(
        padding: sides + above,
        sliver: SliverList.builder(
          itemCount: files.length + (next == null ? 0 : 1),
          itemBuilder: (_, index) {
            if (next is LoadingStatus && index >= files.length - _nearEnd) {
              _askForMore();
            }
            return index < files.length
                ? _row(files[index], canReview: state.canUseServer)
                : _nextPage(next!, isWide: measures.isWide);
          },
        ),
      ),
    ];
  }

  /// After the frame: the list is being built.
  void _askForMore() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _commands.loadMore();
  });

  Widget _row(UploadChildEntry file, {required bool canReview}) => JobRow(
    key: ValueKey(file.id),
    title: file.name,
    details: [file.statusText, ?file.detailText],
    status: uploadJobStatus(file.state, needsAttention: file.needsAttention),
    // One that waits for the review is drawn as done and is not.
    speaksStatus: file.state != .reviewReady || file.needsAttention,
    buttons: [
      if (file.offersReview)
        Button(
          label: 'Review tags',
          spokenLabel: 'Review tags for ${file.name}',
          kind: .primary,
          size: .low,
          enabled: canReview,
          onTap: () => _commands.pressReview(file.id),
        ),
    ],
  );

  Widget _nextPage(LoadStatus next, {required bool isWide}) => switch (next) {
    ErrorStatus(:final message, :final reason, :final canRetry) => Column(
      crossAxisAlignment: .stretch,
      children: [
        StatusLine.failed(
          message,
          action: canRetry
              ? (label: 'Try again', onTap: _commands.pressTryAgain)
              : null,
        ),
        if (reason != null) ReasonLine(reason),
      ],
    ),
    _ => SizedBox(height: isWide ? 62.5 : 50.5, child: const RowShimmer()),
  };
}
