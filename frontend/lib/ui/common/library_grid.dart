import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/card_face.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/told_when_built.dart';

/// What stands in a [LibraryGrid].
enum LibraryTile {
  /// A cover with its words below it. On a wide layout a cover is 140 pixels
  /// wide, the first one 46 pixels from the left edge of the page, and as many
  /// stand beside each other as fit in its margins: 23 pixels apart, or closer
  /// where one more fits then, but no closer than 16. Otherwise they fill the
  /// width: two, or as many more as leave each cover 150 pixels.
  cover,

  /// The frame of an artist, for a wide layout: 376 pixels wide, the first one
  /// 48 pixels from the left edge of the page, and as many beside each other,
  /// 32 pixels apart, as end 34 pixels before its right edge. They are narrower
  /// where one more fits then, but no narrower than 360, and where not even one
  /// fits.
  artistCard,

  /// A large cover with its words below it, for a wide layout: 206 pixels wide,
  /// the first one 56 pixels from the left edge of the page, 28 pixels apart or
  /// closer where one more fits then, but no closer than 20.
  largeCover,
}

/// Tiles in lines from the left, as a sliver with the margins of the page. The
/// tiles of a line begin at the same height, and a line is as high as its
/// highest tile.
///
/// Only the lines in and near the window are built, however many tiles there
/// are. A tile in view keeps its state, such as the keyboard focus, when others
/// come before it or the number of columns changes.
class LibraryGrid extends StatelessWidget {
  const LibraryGrid({
    super.key,
    required this.tile,
    required this.itemCount,
    required this.keyOf,
    required this.itemBuilder,
    required this.onNearEnd,
  });

  final LibraryTile tile;
  final int itemCount;

  /// The key of the tile at an index, which no other tile has.
  final Key Function(int index) keyOf;

  final Widget Function(int index) itemBuilder;

  /// Called once when one of the last lines is built, and again when there are
  /// more tiles and that happens anew. Null while no more tiles may follow; one
  /// that is given while such a line is there is called then.
  final VoidCallback? onNearEnd;

  /// So many lines before the last one more tiles are asked for.
  static const _linesAhead = 3;

  @override
  Widget build(BuildContext context) => _TileKeys(
    builder: (globalKeyOf) => OsmlLayoutBuilder(
      builder: (_, layout) => SliverLayoutBuilder(
        builder: (_, page) => _linesOf(
          _Columns.of(tile, page.crossAxisExtent, layout),
          globalKeyOf,
        ),
      ),
    ),
  );

  Widget _linesOf(_Columns columns, GlobalKey Function(Key tile) globalKeyOf) {
    final count = columns.count;
    final lines = (itemCount / count).ceil();
    final asking = math.max(0, lines - 1 - _linesAhead);
    return SliverPadding(
      padding: EdgeInsets.only(left: columns.left),
      sliver: SliverList.builder(
        itemCount: lines,
        itemBuilder: (_, line) {
          final first = line * count;
          return ToldWhenBuilt(
            // More tiles can leave the same line as the one that asks.
            key: line == asking ? ValueKey(itemCount) : null,
            onBuilt: line == asking ? onNearEnd : null,
            child: Padding(
              padding: EdgeInsets.only(bottom: columns.belowLine),
              child: Row(
                crossAxisAlignment: .start,
                spacing: columns.gap,
                children: [
                  for (
                    var index = first;
                    index < math.min(first + count, itemCount);
                    index++
                  )
                    SizedBox(
                      width: columns.width,
                      child: _tileAt(index, globalKeyOf),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Tab goes through all of a tile before it goes to the next one.
  Widget _tileAt(int index, GlobalKey Function(Key tile) globalKeyOf) {
    final key = keyOf(index);
    return FocusTraversalGroup(
      key: globalKeyOf(key),
      child: KeyedSubtree(key: key, child: itemBuilder(index)),
    );
  }
}

/// The keys of the tiles of one grid, with which a tile takes its state along
/// to another line.
class _TileKeys extends StatefulWidget {
  const _TileKeys({required this.builder});

  final Widget Function(GlobalKey Function(Key tile) keyOf) builder;

  @override
  State<_TileKeys> createState() => _TileKeysState();
}

class _TileKeysState extends State<_TileKeys> {
  final _keys = <Key, GlobalKey>{};

  @override
  Widget build(BuildContext context) =>
      widget.builder((tile) => _keys.putIfAbsent(tile, GlobalKey.new));
}

/// The lines of a [LibraryGrid]: how many tiles stand in one, how wide each is
/// and the room around them.
class _Columns {
  const _Columns({
    required this.count,
    required this.width,
    required this.gap,
    required this.left,
    required this.belowLine,
  });

  factory _Columns.of(LibraryTile tile, double page, OsmlLayout layout) =>
      switch (tile) {
        .artistCard => _Columns._ofArtistCards(page),
        .largeCover => _Columns._ofFixedCovers(
          page,
          margins: (left: 56, right: 28),
          cover: 206,
          gaps: (widest: 28, least: 20),
        ),
        .cover when layout.atLeast(.wide) => _Columns._ofFixedCovers(
          page,
          margins: (left: 46, right: 28),
          cover: 140,
          gaps: (widest: 23, least: 16),
        ),
        .cover => _Columns._ofCovers(
          page,
          inset: CardFace.besideSquareCover(isWide: layout.atLeast(.medium)),
        ),
      };

  factory _Columns._ofArtistCards(double page) {
    final (left, right) = (48.0, 34.0);
    final (widest, narrowest, gap) = (376.0, 360.0, 32.0);
    final room = page - left - right;
    final count = _countIn(room, least: narrowest, gap: gap);
    return _Columns(
      count: count,
      width: math.min(widest, _widthIn(room, count: count, gap: gap)),
      gap: gap,
      left: left,
      belowLine: 18,
    );
  }

  /// Covers that are [cover] pixels wide however many stand on a line.
  factory _Columns._ofFixedCovers(
    double page, {
    required ({double left, double right}) margins,
    required double cover,
    required ({double widest, double least}) gaps,
  }) {
    final inset = CardFace.besideSquareCover(isWide: true);
    final room = page - margins.left - margins.right;
    final count = _countIn(room, least: cover, gap: gaps.least);
    final gap = count == 1
        ? gaps.widest
        : math.min(gaps.widest, (room - count * cover) / (count - 1));
    return _Columns(
      count: count,
      width: cover + 2 * inset,
      gap: gap - 2 * inset,
      left: margins.left - inset,
      belowLine: 2,
    );
  }

  factory _Columns._ofCovers(double page, {required double inset}) {
    final (side, least, narrowGap) = (22.0, 150.0, 14.0);
    // Two cards side by side do not overlap.
    final gap = math.max(narrowGap, 2 * inset);
    final room = page - 2 * side;
    final count = math.max(2, _countIn(room, least: least, gap: gap));
    return _Columns(
      count: count,
      width: _widthIn(room, count: count, gap: gap) + 2 * inset,
      gap: gap - 2 * inset,
      left: side - inset,
      belowLine: 7,
    );
  }

  /// How many tiles that are at least [least] wide have the [room], one at
  /// least.
  static int _countIn(
    double room, {
    required double least,
    required double gap,
  }) => math.max(1, (room + gap) ~/ (least + gap));

  /// That of each of [count] tiles that fill the [room]. A window may have no
  /// width yet.
  static double _widthIn(
    double room, {
    required int count,
    required double gap,
  }) => math.max(0, (room - (count - 1) * gap) / count);

  final int count;

  /// That of a tile.
  final double width;

  /// Between two tiles of a line.
  final double gap;

  /// Before the first tile of a line.
  final double left;
  final double belowLine;
}
