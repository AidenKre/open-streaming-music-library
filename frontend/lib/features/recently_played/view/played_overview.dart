import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/features/recently_played/view/played_items.dart';
import 'package:frontend/features/recently_played/view/played_line.dart';
import 'package:frontend/features/recently_played/view/played_list_status.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/card_face.dart';
import 'package:frontend/ui/common/cover_line.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/overlapping_column.dart';
import 'package:frontend/ui/design/section.dart';

/// The short sections of all kinds, each with as many as have room: under each
/// other, or on a wide layout the tracks at the left and the others at the
/// right.
class PlayedOverview extends StatelessWidget {
  const PlayedOverview(
    this.state,
    this.commands, {
    super.key,
    required this.isWide,
    required this.keyOf,
  });

  final RecentlyPlayedState state;
  final RecentlyPlayedCommands commands;
  final bool isWide;
  final PlayedRowKey keyOf;

  static const _leftOnWide = 42.0;
  static const _rightOnWide = 58.0;

  /// A narrower page has closer columns and smaller covers. That is the case
  /// beside the docked queue in a window of 1280 pixels.
  static const _leastRoomy = 1000.0;
  static const _rightInLessRoom = 44.0;

  static const _columnGap = 32.0;
  static const _columnGapInLessRoom = 17.0;

  /// The part of both columns that the one with the covers has.
  static const _coversShare = 484 / 1148;

  /// Room for four covers beside each other, kept in a narrow window.
  static const _leastCovers = 383.0;

  @override
  Widget build(BuildContext context) {
    if (!isWide) return _column(state.lists);
    return LayoutBuilder(
      builder: (_, page) {
        final isRoomy = page.maxWidth >= _leastRoomy;
        final right = isRoomy ? _rightOnWide : _rightInLessRoom;
        final gap = isRoomy ? _columnGap : _columnGapInLessRoom;
        // A window may have no width yet.
        final room = math.max(0.0, page.maxWidth - _leftOnWide - right - gap);
        return Padding(
          padding: EdgeInsets.only(left: _leftOnWide, right: right),
          child: Row(
            crossAxisAlignment: .start,
            spacing: gap,
            children: [
              Expanded(
                child: _column([
                  for (final list in state.lists)
                    if (list.kind == .tracks) list,
                ]),
              ),
              SizedBox(
                width: math.max(
                  _coversShare * room,
                  isRoomy ? _leastCovers : 0,
                ),
                child: _column([
                  for (final list in state.lists)
                    if (list.kind != .tracks) list,
                ], isRoomy: isRoomy),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _column(List<PlayedList> lists, {bool isRoomy = true}) {
    final sections = [
      for (final list in lists)
        _ShortSection(
          list,
          state,
          commands,
          isWide: isWide,
          isRoomy: isRoomy,
          keyOf: keyOf,
        ),
    ];
    return OverlappingColumn(
      overlaps: [for (final section in sections) section.overNext],
      children: sections,
    );
  }
}

/// The heading of [list] and its first items. It has margins of its own, which
/// the rows of tracks reach into.
class _ShortSection extends StatelessWidget {
  const _ShortSection(
    this.list,
    this.state,
    this.commands, {
    required this.isWide,
    required this.isRoomy,
    required this.keyOf,
  });

  final PlayedList list;
  final RecentlyPlayedState state;
  final RecentlyPlayedCommands commands;
  final bool isWide;

  /// Whether the page is at least 1000 pixels wide. A narrower one, as beside
  /// the docked queue in a window of 1280 pixels, has closer columns and
  /// smaller covers.
  final bool isRoomy;
  final PlayedRowKey keyOf;

  static const _mostTracksOnCompact = 5;

  static const _left = 16.0;
  static const _right = 18.0;
  static const _sideOnWide = 6.0;

  static const _aboveTracks = 4.0;
  static const _aboveCoversOnCompact = 5.0;
  static const _aboveArtistsOnCompact = 10.0;

  /// How far the feet of the covers reach into the next section, whose heading
  /// has empty room above it.
  static const _coversOverNext = 6.0;
  static const _coversOverNextOnWide = 20.0;
  static const _coversOverNextInLessRoom = 12.0;
  static const _artistsOverNextOnWide = 4.0;

  static const _leastArtist = 76.0;

  static const _widestCover = 118.0;
  static const _widestCoverInLessRoom = 76.0;

  /// What the line of the artists leaves free at the right.
  static const _afterArtistsOnCompact = 8.0;

  /// How far it reaches into the section below it.
  double get overNext => switch (list.kind) {
    _ when list.status is! ReadyStatus => 0,
    .artists => isWide ? _artistsOverNextOnWide : 0,
    .albums || .singles when !isWide => _coversOverNext,
    .albums ||
    .singles => isRoomy ? _coversOverNextOnWide : _coversOverNextInLessRoom,
    .tracks => 0,
  };

  @override
  Widget build(BuildContext context) {
    final hasRows = list.status is ReadyStatus;
    final kind = list.kind;
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        _inMargins(
          Section(
            kind.tabLabel,
            seeAll: hasRows
                ? (
                    spokenLabel: 'See all ${kind.tabLabel.toLowerCase()}',
                    onTap: () => commands.pressSeeAll(kind),
                  )
                : null,
            seeAllInk: .firstInk,
          ),
        ),
        if (!hasRows)
          _inMargins(PlayedListStatus(list.status, onTryAgain: commands.retry))
        else if (kind == .tracks)
          _tracks
        else
          _inMargins(
            LayoutBuilder(
              builder: (_, room) => kind == .artists
                  ? _artists(room.maxWidth)
                  : _covers(room.maxWidth),
            ),
          ),
      ],
    );
  }

  Widget _inMargins(Widget part) => Padding(
    padding: EdgeInsets.only(
      left: isWide ? _sideOnWide : _left,
      right: isWide ? _sideOnWide : _right,
    ),
    child: part,
  );

  Widget _artists(double width) {
    final line = CoverLine.filling(
      isWide ? width : width - _afterArtistsOnCompact,
      least: _leastArtist,
      gap: 0,
      most: RecentlyPlayedOverview.sectionLength(.artists),
    );
    return Padding(
      padding: EdgeInsets.only(top: isWide ? 0 : _aboveArtistsOnCompact),
      child: PlayedLine(
        step: line.step,
        tiles: [
          for (final played in list.rows.take(line.count))
            (
              width: line.cover,
              child: KeyedSubtree(
                key: keyOf(.artists, played.item.id),
                child: state.playedArtist(played, commands),
              ),
            ),
        ],
      ),
    );
  }

  CoverLine _coverLine(double width) {
    final most = RecentlyPlayedOverview.sectionLength(list.kind);
    if (!isWide) {
      return CoverLine.filling(width, least: 96, gap: 16, most: most);
    }
    const gap = 10.4;
    return CoverLine.filling(
      // As much is free after the last one as between two.
      width - gap,
      least: 79.6,
      gap: gap,
      most: most,
      widest: isRoomy ? _widestCover : _widestCoverInLessRoom,
    );
  }

  Widget _covers(double width) => OsmlLayoutBuilder(
    builder: (_, layout) => Padding(
      padding: EdgeInsets.only(top: isWide ? 0 : _aboveCoversOnCompact),
      child: state.playedCovers(
        list,
        commands,
        line: _coverLine(width),
        inset: CardFace.besideSquareCover(isWide: layout.atLeast(.medium)),
        keyOf: keyOf,
      ),
    ),
  );

  Widget get _tracks => Padding(
    padding: const EdgeInsets.only(top: _aboveTracks),
    child: Column(
      crossAxisAlignment: .stretch,
      children: [
        for (final played
            in isWide ? list.rows : list.rows.take(_mostTracksOnCompact))
          KeyedSubtree(
            key: keyOf(.tracks, played.item.id),
            child: state.playedTrack(played, commands),
          ),
      ],
    ),
  );
}
