import 'package:flutter/widgets.dart';
import 'package:frontend/features/manage_library/deletions_viewmodel.dart';
import 'package:frontend/features/manage_library/view/deletion_row_view.dart';
import 'package:frontend/features/manage_library/view/manage_library_margins.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';
import 'package:frontend/ui/design/section.dart';

/// The two parts of the page that have a row, and Load more, as one sliver.
class DeletionsLists extends StatelessWidget {
  const DeletionsLists(
    this.state,
    this.commands, {
    super.key,
    required this.layout,
  });

  final DeletionsState state;
  final DeletionsCommands commands;
  final OsmlLayout layout;

  /// The margins of a page that is not wide.
  static const _side = 14.0;

  bool get _isCompact => !layout.atLeast(.medium);

  @override
  Widget build(BuildContext context) => SliverPadding(
    padding: layout.atLeast(.wide)
        ? EdgeInsets.only(
            left: ManageLibraryMargins.left,
            top: context.osml.space(.xs),
            right: ManageLibraryMargins.right,
          )
        : const EdgeInsets.symmetric(horizontal: _side),
    sliver: SliverMainAxisGroup(
      slivers: [
        if (state.unfinished.isNotEmpty)
          ..._part(
            context,
            'Deleting',
            state.unfinished,
            onOpen: commands.openUnfinished,
            areReceipts: false,
          ),
        if (state.receipts.isNotEmpty)
          ..._part(
            context,
            'Receipts',
            state.receipts,
            onOpen: commands.openReceipt,
            areReceipts: true,
            isBelowRows: state.unfinished.isNotEmpty,
          ),
        if (state.hasMore && state.moreStatus is ReadyStatus)
          SliverToBoxAdapter(
            child: Align(
              alignment: .centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 180),
                child: Button(label: 'Load more', onTap: commands.loadMore),
              ),
            ),
          ),
      ],
    ),
  );

  List<Widget> _part(
    BuildContext context,
    String title,
    List<DeletionRow> rows, {
    required ValueChanged<String> onOpen,
    required bool areReceipts,
    bool isBelowRows = false,
  }) => [
    SliverToBoxAdapter(
      // The empty room above the heading reaches into what is before it.
      child: PulledUp(
        by: switch ((_isCompact, isBelowRows)) {
          (true, false) => 8,
          (true, true) => 13,
          (false, false) => 0,
          (false, true) => 6,
        },
        child: Section(title),
      ),
    ),
    SliverPadding(
      key: ValueKey(title),
      padding: _isCompact
          ? EdgeInsets.only(top: context.osml.space(.xs))
          : EdgeInsets.only(
              top: context.osml.space(.sm),
              bottom: context.osml.space(.xs),
            ),
      sliver: rowsWithKeptFocus(
        rows,
        keyOf: (row) => ValueKey(row.id),
        rowOf: (row) => DeletionRowView(
          row,
          commands,
          isReceipt: areReceipts,
          onOpen: onOpen,
        ),
      ),
    ),
  ];
}
