import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/collection_words.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/row_parts.dart';
import 'package:frontend/ui/common/row_press.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// Where the parts of a row of a ranking stand.
enum _Places {
  compact(
    pitch: 62,
    left: 16,
    rankWidth: 20,
    cover: 40,
    coverTop: 2,
    coverGap: 12,
    right: 14,
    playGap: 14,
    playWidth: 64,
  ),
  wide(
    pitch: 64,
    left: 50,
    rankWidth: 36,
    cover: 44,
    coverTop: 0,
    coverGap: 10,
    right: 64,
    playGap: 8,
    playWidth: null,
  );

  const _Places({
    required this.pitch,
    required this.left,
    required this.rankWidth,
    required this.cover,
    required this.coverTop,
    required this.coverGap,
    required this.right,
    required this.playGap,
    required this.playWidth,
  });

  /// From one row to the next.
  final double pitch;
  final double left;
  final double rankWidth;
  final double cover;
  final double coverTop;
  final double coverGap;
  final double right;
  final double playGap;

  /// Null for a button as wide as its label.
  final double? playWidth;
}

/// One row of a ranking: its rank, cover, name, plays, the bar of its
/// listening time and its Play.
class RankingRowView extends StatelessWidget {
  const RankingRowView(this.row, this.commands, {super.key});

  final RankingRow row;
  final RankingCommands commands;

  /// From the top of a row to the parts of its lines.
  static const _aboveTitle = 3.0;
  static const _titleHeight = 21.0;
  static const _subHeight = 23.0;

  /// From the top of a wide row to its plays.
  static const _playsTop = 13.0;

  String get _name => switch (row.item) {
    LibraryTrackRow(:final title) || LibraryAlbumRow(:final title) => title,
    LibraryArtistRow(:final name) => name,
  };

  ItemKind get _kind => switch (row.item) {
    LibraryTrackRow() => ItemKind.track,
    LibraryAlbumRow() => ItemKind.album,
    LibraryArtistRow() => ItemKind.artist,
  };

  String? get _artist => switch (row.item) {
    LibraryTrackRow(:final artist) || LibraryAlbumRow(:final artist) => artist,
    LibraryArtistRow() => null,
  };

  /// What stands below the name. A wide row has the plays at its right.
  String _sub({required bool isWide}) {
    final gone = row.isGone ? rowGoneMessage : null;
    final album = switch (row.item) {
      LibraryTrackRow(:final album) => album,
      LibraryAlbumRow() || LibraryArtistRow() => null,
    };
    return [
      if (isWide) ...[
        if (gone == null) ?_artist,
        if (gone == null) ?album,
        ?gone,
      ] else ...[
        if (gone == null) ?_artist,
        ?gone,
        ?row.plays,
      ],
    ].join('  ·  ');
  }

  @override
  Widget build(BuildContext context) {
    final canTap = !row.isGone && (_kind != ItemKind.track || row.canPlay);
    RowMenuCallback? menu(RowMenuCallback command) =>
        row.isGone ? null : command;
    return RowPress(
      id: row.id,
      spokenText: [
        '${row.rank}',
        _name,
        ?_artist,
        ?row.plays,
        if (row.isGone) rowGoneMessage,
      ].join(', '),
      tickBox: null,
      takesTap: canTap,
      actions: const [],
      onTap: commands.tapRow,
      onLongPress: menu(commands.longPressRow),
      onRightClick: menu(commands.rightClickRow),
      onMore: null,
      builder: (input) {
        final places = input.isWide ? _Places.wide : _Places.compact;
        return RowFrame(
          isPressed: input.isPressed,
          emphasis: input.emphasisOf(null),
          groundInsets: EdgeInsets.zero,
          seed: row.rank,
          minHeight: places.pitch * textScaleOf(context),
          rule: (left: places.left, right: places.right, bottom: 0),
          child: _parts(context, places),
        );
      },
    );
  }

  Widget _parts(BuildContext context, _Places places) {
    final scale = math.max(1.0, textScaleOf(context));
    final osml = context.osml;
    final muted = osml.color(.textMuted);
    final isWide = places == _Places.wide;
    return Padding(
      padding: EdgeInsets.only(left: places.left, right: places.right),
      child: Row(
        crossAxisAlignment: .start,
        children: [
          SizedBox(
            width: places.rankWidth * scale,
            child: RowPart(
              canPlay: row.canPlay,
              tickBox: null,
              child: Padding(
                padding: const EdgeInsets.only(top: _aboveTitle),
                child: Text(
                  '${row.rank}',
                  maxLines: 1,
                  softWrap: false,
                  overflow: .visible,
                  style: osml
                      .type(.body)
                      .copyWith(color: muted, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.only(top: places.coverTop),
            child: RowPart(
              canPlay: row.canPlay,
              tickBox: null,
              child: SizedBox.square(dimension: places.cover, child: _cover()),
            ),
          ),
          SizedBox(width: places.coverGap),
          Expanded(child: _lines(context, places, scale)),
          if (isWide)
            RowPart(
              canPlay: row.canPlay,
              tickBox: null,
              child: Padding(
                padding: EdgeInsets.only(left: osml.space(.sm), top: _playsTop),
                child: Text(
                  row.plays ?? '',
                  style: osml.type(.body).copyWith(color: muted),
                ),
              ),
            ),
          SizedBox(width: places.playGap),
          _play(places),
        ],
      ),
    );
  }

  Widget _cover() => ItemCover(
    shape: _kind.coverShape,
    tapeInk: null,
    seed: row.rank,
    child: Cover(row.item.coverArtId, shape: _kind.coverShape, seed: row.rank),
  );

  Widget _lines(BuildContext context, _Places places, double scale) {
    final osml = context.osml;
    Widget line(
      String text,
      double height,
      OsmlType type,
      OsmlColor color, [
      FontWeight? weight,
    ]) => SizedBox(
      height: height * scale,
      child: Text(
        text,
        maxLines: 1,
        overflow: .ellipsis,
        style: osml
            .type(type)
            .copyWith(color: osml.color(color), fontWeight: weight),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: _aboveTitle),
      child: Column(
        crossAxisAlignment: .stretch,
        mainAxisSize: .min,
        children: [
          RowPart(
            canPlay: row.canPlay,
            tickBox: null,
            child: Column(
              crossAxisAlignment: .stretch,
              children: [
                line(_name, _titleHeight, .body, .text, FontWeight.w500),
                line(
                  _sub(isWide: places == _Places.wide),
                  _subHeight,
                  .detail,
                  .textMuted,
                ),
              ],
            ),
          ),
          ProgressBar(label: 'Listening time of $_name', value: row.share),
        ],
      ),
    );
  }

  /// A row that left the library keeps the room.
  Widget _play(_Places places) {
    if (row.isGone) return SizedBox(width: places.playWidth ?? 68);
    return SizedBox(
      width: places.playWidth,
      height: 44,
      child: Button(
        label: 'Play',
        spokenLabel: 'Play $_name',
        enabled: row.canPlay,
        onTap: () => commands.pressRowPlay(row.id),
      ),
    );
  }
}
