import 'package:flutter/widgets.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/downloads/view/download_rows.dart';
import 'package:frontend/features/downloads/view/downloads_measures.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/keeps_focus_within.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/steady_columns.dart';

/// The lists of the page that have a row, as one sliver. On a wide layout
/// Finished has a column of its own, whether or not another list is there, so
/// that it stays in its place when the last download ends.
class DownloadsLists extends StatelessWidget {
  const DownloadsLists(
    this.state,
    this.commands, {
    super.key,
    required this.measures,
  });

  final DownloadsState state;
  final DownloadsCommands commands;
  final DownloadsMeasures measures;

  bool get _isCompact => measures == .compact;

  @override
  Widget build(BuildContext context) {
    final underWay = _underWay(context);
    final finished = _finished(context);
    return SliverPadding(
      padding: EdgeInsets.only(left: measures.left, right: measures.right),
      sliver: KeepsFocusWithin(
        child: measures == .wide
            ? SteadyColumns(
                slivers: [
                  SliverCrossAxisExpanded(
                    flex: 572,
                    sliver: SliverMainAxisGroup(slivers: underWay),
                  ),
                  const SliverCrossAxisExpanded(
                    flex: 70,
                    sliver: SliverToBoxAdapter(),
                  ),
                  SliverCrossAxisExpanded(
                    flex: 526,
                    sliver: SliverMainAxisGroup(slivers: finished),
                  ),
                ],
              )
            : SliverMainAxisGroup(slivers: [...underWay, ...finished]),
      ),
    );
  }

  /// Active and Queued.
  List<Widget> _underWay(BuildContext context) => [
    if (state.active.isNotEmpty)
      ..._list(
        context,
        head: const Section('Active'),
        raisedBy: measures.raisedHead,
        rows: state.active,
        keyOf: _keyOfTrack,
        rowOf: (row) => activeDownloadRow(
          row,
          commands,
          usualQuality: state.quality,
          isCompact: _isCompact,
        ),
      ),
    if (state.queued.isNotEmpty)
      ..._list(
        context,
        head: const Section('Queued'),
        raisedBy: state.active.isEmpty
            ? measures.raisedHead
            : measures.raisedAfterProgress,
        rows: state.queued,
        keyOf: (row) => switch (row) {
          QueuedTrackRow() => _keyOfTrack(row),
          QueuedAlbumRow(:final albumId) => ValueKey(albumId),
        },
        rowOf: (row) => queuedDownloadRow(
          row,
          commands,
          usualQuality: state.quality,
          isCompact: _isCompact,
        ),
      ),
  ];

  List<Widget> _finished(BuildContext context) => [
    if (state.finished.isNotEmpty)
      ..._list(
        context,
        head: _FinishedHead(measures, onClear: commands.pressClear),
        raisedBy: measures.raisedHead,
        rows: state.finished,
        keyOf: _keyOfTrack,
        rowOf: (row) =>
            finishedDownloadRow(row, commands, isCompact: _isCompact),
      ),
  ];

  static Key _keyOfTrack(TrackDownloadRow row) => ValueKey(row.id);

  /// The [head], its empty room above reaching [raisedBy] pixels into what
  /// stands before it, and the [rows].
  List<Widget> _list<R extends Object>(
    BuildContext context, {
    required Widget head,
    required double raisedBy,
    required List<R> rows,
    required Key Function(R row) keyOf,
    required JobRow Function(R row) rowOf,
  }) => [
    SliverToBoxAdapter(
      child: PulledUp(by: raisedBy, child: head),
    ),
    SliverPadding(
      // The rows of a list stay when the list before it goes.
      key: ValueKey(R),
      padding: _isCompact
          ? EdgeInsets.only(top: context.osml.space(.xs))
          : EdgeInsets.only(
              top: context.osml.space(.sm),
              bottom: context.osml.space(.xs),
            ),
      sliver: rowsWithKeptFocus(rows, keyOf: keyOf, rowOf: rowOf),
    ),
  ];
}

/// The heading 'Finished' with Clear at the right end, and the rule under both.
class _FinishedHead extends StatelessWidget {
  const _FinishedHead(this.measures, {required this.onClear});

  final DownloadsMeasures measures;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      const Positioned(
        left: 0,
        right: 0,
        bottom: 2,
        child: Rule(color: .borderStrong, seed: 9),
      ),
      Row(
        crossAxisAlignment: .start,
        children: [
          const Expanded(child: Section('Finished', ruled: false)),
          Padding(
            padding: EdgeInsets.only(
              top: measures.aboveClear,
              bottom: measures.belowClear,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: measures.clearWidth,
                maxHeight: 44,
              ),
              child: Button(label: 'Clear', onTap: onClear),
            ),
          ),
        ],
      ),
    ],
  );
}
