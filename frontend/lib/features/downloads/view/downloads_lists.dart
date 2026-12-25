import 'package:flutter/widgets.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/downloads/view/download_rows.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/section.dart';

/// The lists of the page that have a row, as one sliver. On a wide [layout]
/// Finished has a column of its own, whether or not another list is there, so
/// that it stays in its place when the last download ends.
class DownloadsLists extends StatelessWidget {
  const DownloadsLists(
    this.state,
    this.commands, {
    super.key,
    required this.layout,
  });

  final DownloadsState state;
  final DownloadsCommands commands;
  final OsmlLayout layout;

  bool get _isCompact => !layout.atLeast(.medium);

  @override
  Widget build(BuildContext context) => layout.atLeast(.wide)
      ? SliverPadding(
          padding: const EdgeInsets.only(left: 48, right: 64),
          sliver: SliverCrossAxisGroup(
            slivers: [
              SliverCrossAxisExpanded(
                flex: 572,
                sliver: SliverMainAxisGroup(slivers: _underWay),
              ),
              const SliverCrossAxisExpanded(
                flex: 70,
                sliver: SliverToBoxAdapter(),
              ),
              SliverCrossAxisExpanded(
                flex: 526,
                sliver: SliverMainAxisGroup(slivers: _finished),
              ),
            ],
          ),
        )
      : SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          sliver: SliverMainAxisGroup(slivers: [..._underWay, ..._finished]),
        );

  /// Active and Queued.
  List<Widget> get _underWay => [
    if (state.active.isNotEmpty)
      ..._list(
        head: const Section('Active'),
        raisedBy: _raised,
        rows: state.active,
        rowOf: (row) => activeDownloadRow(row, commands, isCompact: _isCompact),
      ),
    if (state.queued.isNotEmpty)
      ..._list(
        head: const Section('Queued'),
        raisedBy: state.active.isEmpty
            ? _raised
            // The last row before it ends with a progress line, not a rule.
            : 15,
        rows: state.queued,
        rowOf: (row) => queuedDownloadRow(row, commands, isCompact: _isCompact),
      ),
  ];

  List<Widget> get _finished => [
    if (state.finished.isNotEmpty)
      ..._list(
        head: _FinishedHead(
          isWide: layout.atLeast(.wide),
          onClear: commands.pressClear,
        ),
        raisedBy: _raised,
        rows: state.finished,
        rowOf: (row) =>
            finishedDownloadRow(row, commands, isCompact: _isCompact),
      ),
  ];

  /// So far a heading is raised on a compact layout. Clear stands no higher in
  /// its line than that, so it covers nothing of the row before it.
  static const _raised = 8.0;

  /// The [head] and the [rows] below it. On a compact layout the empty room
  /// above the heading reaches [raisedBy] pixels into what stands before it.
  List<Widget> _list<R>({
    required Widget head,
    required double raisedBy,
    required List<R> rows,
    required JobRow Function(R row) rowOf,
  }) => [
    SliverToBoxAdapter(
      child: PulledUp(by: _isCompact ? raisedBy : 0, child: head),
    ),
    SliverPadding(
      padding: _isCompact
          ? const EdgeInsets.only(top: 4)
          : const EdgeInsets.only(top: 10, bottom: 2),
      sliver: SliverList.builder(
        itemCount: rows.length,
        itemBuilder: (_, index) => rowOf(rows[index]),
      ),
    ),
  ];
}

/// The heading 'Finished' with Clear at the right end, and the rule under both.
class _FinishedHead extends StatelessWidget {
  const _FinishedHead({required this.isWide, required this.onClear});

  final bool isWide;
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
            padding: isWide
                ? const EdgeInsets.only(top: 10, bottom: 12)
                : const EdgeInsets.only(top: 8, bottom: 14),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: isWide ? 110 : 90,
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
