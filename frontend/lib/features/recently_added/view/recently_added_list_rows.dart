import 'package:flutter/widgets.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/features/recently_added/view/recently_added_items.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';

/// The rows of a tab as a sliver. Near the end more are asked for while more
/// may follow.
class RecentlyAddedListRows extends StatelessWidget {
  const RecentlyAddedListRows(
    this.state,
    this.list,
    this.commands, {
    super.key,
    required this.isWide,
    required this.keyOf,
  });

  final RecentlyAddedState state;
  final RecentlyAddedList list;
  final RecentlyAddedCommands commands;
  final bool isWide;
  final RecentlyAddedItemKey keyOf;

  static const _above = 15.0;
  static const _aboveOnWide = 1.0;
  static const _leftOnWide = 42.0;
  static const _rightOnWide = 58.0;

  VoidCallback? get _onNearEnd =>
      state.moreStatus is LoadingStatus ? commands.loadMore : null;

  @override
  Widget build(BuildContext context) => SliverPadding(
    padding: isWide
        ? const EdgeInsets.only(
            left: _leftOnWide,
            top: _aboveOnWide,
            right: _rightOnWide,
          )
        : const EdgeInsets.only(top: _above),
    sliver: rowsWithKeptFocus(
      list.rows,
      keyOf: (added) => keyOf(list.kind, added.row.id),
      rowOf: _row,
      onNearEnd: _onNearEnd,
    ),
  );

  Widget _row(RecentlyAddedRow<LibraryRow> added) {
    final items = RecentlyAddedItems(state, commands, isWide: isWide);
    final when = added.when;
    return switch (added.row) {
      final LibraryArtistRow artist => items.artistRow(
        RecentlyAddedRow(artist, when: when),
      ),
      final LibraryAlbumRow album => items.albumRow(
        RecentlyAddedRow(album, when: when),
      ),
      final LibraryTrackRow track => items.trackRow(
        list.kind,
        RecentlyAddedRow(track, when: when),
      ),
    };
  }
}
