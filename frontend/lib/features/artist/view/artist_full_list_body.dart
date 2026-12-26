import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/artist/view/artist_head_parts.dart';
import 'package:frontend/features/artist/view/artist_rows.dart';
import 'package:frontend/features/artist/view/artist_section_heading.dart';
import 'package:frontend/features/artist/view/artist_words.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/library_grid.dart';
import 'package:frontend/ui/common/order_button.dart';
import 'package:frontend/ui/design/head_above_list.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/told_when_built.dart';

/// What stands above the rows of a full list: Play and Shuffle for all of it,
/// its order, and the line of the sync.
class ArtistListHead extends StatelessWidget {
  const ArtistListHead(
    this.state,
    this.list,
    this.commands, {
    super.key,
    required this.isWide,
  });

  final ArtistState state;
  final ArtistFullList list;
  final ArtistCommands commands;
  final bool isWide;

  static const _side = 14.0;
  static const _leftOnWide = 48.0;
  static const _rightOnWide = 64.0;
  static const _aboveOnWide = 18.5;
  static const _aboveOrder = 6.0;
  static const _aboveRuleOnWide = 8.0;

  /// Right of the order on a wide page.
  static const _afterOrder = 128.0;

  @override
  Widget build(BuildContext context) => HeadAboveList(
    child: Padding(
      padding: isWide
          ? const EdgeInsets.only(
              left: _leftOnWide,
              top: _aboveOnWide,
              right: _rightOnWide,
            )
          : const EdgeInsets.symmetric(horizontal: _side),
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          if (isWide)
            Row(
              crossAxisAlignment: .start,
              children: [
                Expanded(child: _playRow),
                NamedControl.order(_order),
                const SizedBox(width: _afterOrder),
              ],
            )
          else ...[
            _playRow,
            const SizedBox(height: _aboveOrder),
            Align(alignment: .centerLeft, child: _order),
          ],
          if (isWide) const SizedBox(height: _aboveRuleOnWide),
          const Rule(color: .borderStrong, seed: 14),
          state.syncLineView(commands),
        ],
      ),
    ),
  );

  Widget get _playRow =>
      ArtistPlayRow(state, commands, what: list.section.label.toLowerCase());

  OrderButton get _order => OrderButton(
    sorts: list.section.sorts,
    chosen: list.sort,
    isWide: isWide,
    saysSort: !isWide,
    onChosen: commands.setSort,
  );
}

/// The rows of a full list as a sliver: a grid of covers for the albums, else
/// a row for each. Near the end more are asked for while more may follow.
class ArtistListRows extends StatelessWidget {
  const ArtistListRows(
    this.state,
    this.list,
    this.commands, {
    super.key,
    required this.isWide,
    required this.keyOf,
  });

  final ArtistState state;
  final ArtistFullList list;
  final ArtistCommands commands;
  final bool isWide;
  final ArtistRowKey keyOf;

  /// So many rows before the last one more are asked for.
  static const _rowsAhead = 10;

  static const _aboveGrid = 16.0;
  static const _aboveRows = 2.0;
  static const _leftOnWide = 44.0;
  static const _rightOnWide = 54.0;
  static const _aboveEmpty = 18.0;
  static const _emptyLeft = 22.0;
  static const _emptyRight = 16.0;

  /// From the start of one row to the next. On a wide page those of the tracks,
  /// which are on one line, are closer.
  static const _rowHeight = 56.0;
  static const _wideTrackHeight = 48.0;

  VoidCallback? get _onNearEnd =>
      list.moreStatus is LoadingStatus ? commands.loadMore : null;

  double get _left => isWide ? _leftOnWide : 0;

  double get _right => isWide ? _rightOnWide : 0;

  @override
  Widget build(BuildContext context) {
    if (list.rows.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            _left + _emptyLeft,
            _aboveEmpty,
            _right + _emptyRight,
            0,
          ),
          child: EmptyArtistSection(list.section),
        ),
      );
    }
    return switch (list.section) {
      .albums => SliverPadding(
        padding: const EdgeInsets.only(top: _aboveGrid),
        sliver: _albums(list.rows.cast<LibraryAlbumRow>()),
      ),
      .singles || .tracks => SliverPadding(
        padding: EdgeInsets.fromLTRB(_left, _aboveRows, _right, 0),
        sliver: _tracks(list.rows.cast<LibraryTrackRow>()),
      ),
    };
  }

  Widget _albums(List<LibraryAlbumRow> albums) => LibraryGrid(
    tile: isWide ? .largeCover : .cover,
    itemCount: albums.length,
    keyOf: (index) => keyOf(.albums, albums[index].id),
    itemBuilder: (index) =>
        state.albumCard(albums[index], commands, hasMore: isWide),
    onNearEnd: _onNearEnd,
  );

  Widget _tracks(List<LibraryTrackRow> tracks) {
    final asking = tracks[math.max(0, tracks.length - _rowsAhead)].id;
    final height = isWide && list.section == .tracks
        ? _wideTrackHeight
        : _rowHeight;
    return rowsWithKeptFocus(
      tracks,
      keyOf: (track) => keyOf(list.section, track.id),
      rowOf: (track) => ToldWhenBuilt(
        onBuilt: track.id == asking ? _onNearEnd : null,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: height),
          child: state.trackRow(
            list.section,
            track,
            commands,
            hasCover: true,
            isWide: isWide,
            isRuled: track != tracks.last,
          ),
        ),
      ),
    );
  }
}
