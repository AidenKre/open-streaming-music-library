import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/manage_library/manage_library_viewmodel.dart';
import 'package:frontend/features/manage_library/view/manage_library_margins.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';
import 'package:frontend/ui/design/told_when_built.dart';

/// The tracks of the library as a sliver, each with a tick box. Near the end
/// more are asked for while more may follow.
class ManageLibraryRows extends StatelessWidget {
  const ManageLibraryRows(
    this.state,
    this.commands, {
    super.key,
    required this.isWide,
  });

  final ManageLibraryState state;
  final ManageLibraryCommands commands;
  final bool isWide;

  /// So many rows before the last one more tracks are asked for.
  static const _rowsAhead = 10;

  static Key _keyOf(ManagedTrackRow row) => ValueKey('manage.row.${row.id}');

  @override
  Widget build(BuildContext context) {
    final rows = state.rows;
    final asking = rows.isEmpty || state.moreStatus is! LoadingStatus
        ? null
        : rows[math.max(0, rows.length - _rowsAhead)].id;
    return SliverPadding(
      padding: isWide
          ? const EdgeInsets.only(
              left: ManageLibraryMargins.left - ManageLibraryMargins.outside,
              right: ManageLibraryMargins.right - ManageLibraryMargins.outside,
            )
          : EdgeInsets.only(top: context.osml.space(.sm)),
      sliver: rowsWithKeptFocus(
        rows,
        keyOf: _keyOf,
        rowOf: (row) => ToldWhenBuilt(
          onBuilt: row.id == asking ? commands.loadMore : null,
          child: _row(row),
        ),
      ),
    );
  }

  TrackRow _row(ManagedTrackRow managed) {
    final ManagedTrackRow(:row, :serverBytes) = managed;
    return TrackRow(
      id: row.id,
      cover: Cover(row.coverArtId),
      title: row.title,
      artist: row.artist,
      album: row.album,
      length: row.length,
      detail: serverBytes == null ? null : formatBytesBriefly(serverBytes),
      factsBeside: true,
      isPlaying: row.isPlaying,
      tickBox: state.pickedIds.contains(row.id) ? .ticked : .empty,
      ruled: true,
      onTap: commands.tapRow,
    );
  }
}
