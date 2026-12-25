import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/features/recently_added/view/recently_added_items.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';
import 'package:frontend/ui/design/told_when_built.dart';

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

  /// So many rows before the last one more are asked for.
  static const _rowsAhead = 10;

  static const _above = 15.0;
  static const _aboveOnWide = 1.0;
  static const _leftOnWide = 42.0;
  static const _rightOnWide = 58.0;

  VoidCallback? get _onNearEnd =>
      state.moreStatus is LoadingStatus ? commands.loadMore : null;

  @override
  Widget build(BuildContext context) {
    final rows = list.rows;
    final asking = rows.isEmpty
        ? null
        : rows[math.max(0, rows.length - _rowsAhead)].row.id;
    return SliverPadding(
      padding: isWide
          ? const EdgeInsets.only(
              left: _leftOnWide,
              top: _aboveOnWide,
              right: _rightOnWide,
            )
          : const EdgeInsets.only(top: _above),
      sliver: rowsWithKeptFocus(
        rows,
        keyOf: (added) => keyOf(list.kind, added.row.id),
        rowOf: (added) => ToldWhenBuilt(
          onBuilt: added.row.id == asking ? _onNearEnd : null,
          child: _row(added, isRuled: added != rows.last),
        ),
      ),
    );
  }

  Widget _row(RecentlyAddedRow<LibraryRow> added, {required bool isRuled}) {
    final items = RecentlyAddedItems(
      commands,
      isBusy: state.isBusy,
      isWide: isWide,
    );
    final when = added.when;
    return switch (added.row) {
      final LibraryArtistRow artist => items.artistRow(
        RecentlyAddedRow(artist, when: when),
        isRuled: isRuled,
      ),
      final LibraryAlbumRow album => items.albumRow(
        RecentlyAddedRow(album, when: when),
        isRuled: isRuled,
      ),
      final LibraryTrackRow track => items.trackRow(
        list.kind,
        RecentlyAddedRow(track, when: when),
        isRuled: isRuled,
      ),
    };
  }
}
