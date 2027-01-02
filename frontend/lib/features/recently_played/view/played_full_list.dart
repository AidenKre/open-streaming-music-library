import 'package:flutter/widgets.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/features/recently_played/view/played_items.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/library_grid.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';

/// Everything read so far of the one [list] of a page, as a sliver: tracks in
/// rows, the other kinds in a grid of covers. Near the end more are asked for
/// while more may follow.
class PlayedFullList extends StatelessWidget {
  const PlayedFullList(
    this.list,
    this.state,
    this.commands, {
    super.key,
    required this.isWide,
    required this.keyOf,
  });

  final PlayedList list;
  final RecentlyPlayedState state;
  final RecentlyPlayedCommands commands;
  final bool isWide;
  final PlayedRowKey keyOf;

  /// Beside the rows of tracks on a wide layout.
  static const _left = 42.0;
  static const _right = 58.0;

  VoidCallback? get _onNearEnd =>
      list.moreStatus is LoadingStatus ? commands.loadMore : null;

  @override
  Widget build(BuildContext context) => switch (list.kind) {
    .artists || .albums || .singles => LibraryGrid(
      tile: .cover,
      itemCount: list.rows.length,
      keyOf: (index) => keyOf(list.kind, list.rows[index].item.id),
      itemBuilder: (index) =>
          state.playedCard(list.kind, list.rows[index], commands),
      onNearEnd: _onNearEnd,
    ),
    .tracks => SliverPadding(
      padding: isWide
          ? const EdgeInsets.only(left: _left, right: _right)
          : EdgeInsets.zero,
      sliver: rowsWithKeptFocus(
        list.rows,
        keyOf: (played) => keyOf(.tracks, played.item.id),
        rowOf: (played) => state.playedTrack(played, commands),
        onNearEnd: _onNearEnd,
      ),
    ),
  };
}
