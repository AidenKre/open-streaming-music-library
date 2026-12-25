import 'package:flutter/widgets.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/features/recently_added/view/recently_added_items.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/cards_on_one_line.dart';
import 'package:frontend/ui/design/section.dart';

/// The sections of All: the first artists as round pictures, albums as covers,
/// singles and tracks, each under a heading whose 'See all' goes to its tab. A
/// kind without a row has no section.
///
/// On a wide page a line has as many artists, albums and singles as fit, and
/// the singles are cards. On any other the artists and the albums are shelves
/// that scroll sideways, and the singles are rows.
class RecentlyAddedOverviewSections extends StatelessWidget {
  const RecentlyAddedOverviewSections(
    this.state,
    this.overview,
    this.commands, {
    super.key,
    required this.isWide,
    required this.keyOf,
  });

  final RecentlyAddedState state;
  final RecentlyAddedOverview overview;
  final RecentlyAddedCommands commands;
  final bool isWide;
  final RecentlyAddedItemKey keyOf;

  RecentlyAddedItems get _items =>
      RecentlyAddedItems(commands, isBusy: state.isBusy, isWide: isWide);

  @override
  Widget build(BuildContext context) {
    final RecentlyAddedOverview(:artists, :albums, :singles, :tracks) =
        overview;
    final look = isWide ? _SectionLook.wide : _SectionLook.compact;
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        if (artists.isNotEmpty)
          ..._section(
            .artists,
            look.artists,
            _shelf(look.artistShelf, [
              for (final artist in artists)
                _keyed(.artists, artist, _items.artistTile(artist)),
            ]),
          ),
        if (albums.isNotEmpty)
          ..._section(
            .albums,
            look.albums,
            _shelf(look.albumShelf, [
              for (final album in albums)
                _keyed(.albums, album, _items.albumCard(album)),
            ]),
          ),
        if (singles.isNotEmpty)
          ..._section(
            .singles,
            look.singles,
            isWide
                ? _shelf(_singleCards, [
                    for (final single in singles)
                      _keyed(.singles, single, _items.singleCard(single)),
                  ])
                : _rows(.singles, singles),
          ),
        if (tracks.isNotEmpty)
          ..._section(.tracks, look.tracks, _rows(.tracks, tracks)),
      ],
    );
  }

  static const _singleCards = _Shelf(
    left: 64,
    right: 64,
    cardWidth: 276,
    gap: 16,
  );

  static const _headingLeft = 18.0;
  static const _headingLeftOnWide = 48.0;
  static const _headingRightOnWide = 64.0;
  static const _rowsLeftOnWide = 42.0;
  static const _rowsRightOnWide = 58.0;

  List<Widget> _section(MediaKind kind, _Around around, Widget content) => [
    _LappedOver(
      above: around.lapAbove,
      below: around.lapBelow,
      child: Padding(
        padding: isWide
            ? const EdgeInsets.only(
                left: _headingLeftOnWide,
                right: _headingRightOnWide,
              )
            : const EdgeInsets.symmetric(horizontal: _headingLeft),
        child: Section(
          kind.tabLabel,
          heading: .display,
          seeAll: (
            spokenLabel: 'See all ${kind.tabLabel.toLowerCase()}',
            onTap: () => commands.pressSeeAll(kind),
          ),
          seeAllInk: .firstInk,
          ruled: false,
        ),
      ),
    ),
    SizedBox(height: around.gapAbove),
    content,
    SizedBox(height: around.gapBelow),
  ];

  Widget _keyed(MediaKind kind, RecentlyAddedRow added, Widget child) =>
      KeyedSubtree(key: keyOf(kind, added.row.id), child: child);

  Widget _shelf(_Shelf shelf, List<Widget> cards) {
    final margin = EdgeInsets.only(left: shelf.left, right: shelf.right);
    if (isWide) {
      return Padding(
        padding: margin,
        child: CardsOnOneLine(
          cardWidth: shelf.cardWidth,
          gap: shelf.gap,
          cards: cards,
        ),
      );
    }
    return SingleChildScrollView(
      scrollDirection: .horizontal,
      clipBehavior: .none,
      padding: margin,
      child: Row(
        crossAxisAlignment: .start,
        spacing: shelf.gap,
        children: [
          for (final card in cards)
            SizedBox(width: shelf.cardWidth, child: card),
        ],
      ),
    );
  }

  Widget _rows(MediaKind kind, List<RecentlyAddedRow<LibraryTrackRow>> rows) =>
      Padding(
        padding: isWide
            ? const EdgeInsets.only(
                left: _rowsLeftOnWide,
                right: _rowsRightOnWide,
              )
            : EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            for (final track in rows)
              _keyed(
                kind,
                track,
                _items.trackRow(kind, track, isRuled: track != rows.last),
              ),
          ],
        ),
      );
}

/// Where the cards of a section stand.
@immutable
class _Shelf {
  const _Shelf({
    required this.left,
    required this.right,
    required this.cardWidth,
    this.gap = 0,
  });

  final double left;
  final double right;
  final double cardWidth;
  final double gap;
}

/// What is around the heading and the content of a section. The room that a
/// heading keeps free for the press on 'See all' laps over its neighbours.
@immutable
class _Around {
  const _Around({
    this.lapAbove = 0,
    this.lapBelow = 0,
    this.gapAbove = 0,
    this.gapBelow = 0,
  });

  final double lapAbove;
  final double lapBelow;
  final double gapAbove;
  final double gapBelow;
}

enum _SectionLook {
  compact(
    artists: _Around(gapAbove: 1),
    artistShelf: _Shelf(left: 14, right: 14, cardWidth: 88),
    albums: _Around(lapAbove: 6, lapBelow: 4, gapBelow: 2),
    albumShelf: _Shelf(left: 15, right: 15, cardWidth: 107),
    singles: _Around(lapBelow: 3, gapBelow: 5),
    tracks: _Around(lapBelow: 3),
  ),
  wide(
    artists: _Around(gapAbove: 1),
    artistShelf: _Shelf(left: 44, right: 64, cardWidth: 232),
    albums: _Around(lapAbove: 9, lapBelow: 5),
    albumShelf: _Shelf(left: 44, right: 64, cardWidth: 156, gap: 40),
    singles: _Around(lapAbove: 5, lapBelow: 1, gapBelow: 13),
    tracks: _Around(gapAbove: 5),
  );

  const _SectionLook({
    required this.artists,
    required this.artistShelf,
    required this.albums,
    required this.albumShelf,
    required this.singles,
    required this.tracks,
  });

  final _Around artists;
  final _Shelf artistShelf;
  final _Around albums;
  final _Shelf albumShelf;
  final _Around singles;
  final _Around tracks;
}

/// [child], a heading, of which so many pixels [above] and [below] lie over
/// what is before and after it.
class _LappedOver extends StatelessWidget {
  const _LappedOver({
    required this.above,
    required this.below,
    required this.child,
  });

  final double above;
  final double below;
  final Widget child;

  static const _height = 48.0;

  @override
  Widget build(BuildContext context) {
    final lap = above + below;
    return Align(
      alignment: Alignment(0, lap == 0 ? 0 : 2 * above / lap - 1),
      heightFactor: 1 - lap / _height,
      child: child,
    );
  }
}
