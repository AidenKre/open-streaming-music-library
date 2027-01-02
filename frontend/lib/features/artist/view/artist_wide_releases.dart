import 'package:flutter/widgets.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/artist/view/artist_rows.dart';
import 'package:frontend/features/artist/view/artist_section_heading.dart';
import 'package:frontend/features/artist/view/artist_wide_measures.dart';
import 'package:frontend/ui/common/cover_line.dart';

/// The lower part of the overview on a wide layout: one line of albums and one
/// of singles, each with as many as fit on it.
class ArtistWideReleases extends StatelessWidget {
  const ArtistWideReleases(
    this.state,
    this.header,
    this.overview,
    this.commands, {
    super.key,
    required this.keyOf,
  });

  final ArtistState state;
  final ArtistHeader header;
  final ArtistOverview overview;
  final ArtistCommands commands;
  final ArtistRowKey keyOf;

  static const _aboveAlbums = 2.8;
  static const _albumCover = 96.0;
  static const _albumWidth = 176.0;
  static const _albumGap = 18.0;
  static const _aboveSingles = 3.2;
  static const _singleGap = 16.0;
  static const _emptyLeft = ArtistSectionHeading.reach + 2;
  static const _aboveNoAlbums = 15.0;
  static const _aboveNoSingles = 18.0;
  static const _aroundEmpty = 30.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, page) {
      final measures = ArtistWideMeasures.of(page.maxWidth);
      return Padding(
        padding: EdgeInsets.only(
          left: artistWideLeft - ArtistSectionHeading.reach,
          right: measures.right,
        ),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            const SizedBox(height: _aboveAlbums),
            ..._albums,
            ..._singlesIn(measures),
          ],
        ),
      );
    },
  );

  ArtistSectionHeading _heading(
    ArtistSection section, {
    required bool isEmpty,
  }) => ArtistSectionHeading(
    section,
    count: header.countOf(section),
    isWide: true,
    onTap: isEmpty ? null : () => commands.setSection(section),
  );

  Widget _empty(
    ArtistSection section, {
    required double above,
    String? reason,
  }) => Padding(
    padding: EdgeInsets.fromLTRB(_emptyLeft, above, 0, _aroundEmpty - above),
    child: EmptyArtistSection(
      section,
      // What is not downloaded could make it false.
      reason: state.isOffline ? null : reason,
    ),
  );

  List<Widget> get _albums => [
    _heading(.albums, isEmpty: overview.albums.isEmpty),
    if (overview.albums.isEmpty)
      _empty(
        .albums,
        above: _aboveNoAlbums,
        reason: overview.singles.isEmpty
            ? null
            : 'Tracks with no album tag are under Singles.',
      )
    else
      _OneLine(
        cardWidth: _albumWidth,
        gap: _albumGap,
        cards: [
          for (final album in overview.albums)
            KeyedSubtree(
              key: keyOf(.albums, album.id),
              child: state.albumCard(album, commands, coverSize: _albumCover),
            ),
        ],
      ),
  ];

  List<Widget> _singlesIn(ArtistWideMeasures measures) => [
    _heading(.singles, isEmpty: overview.singles.isEmpty),
    if (overview.singles.isEmpty)
      _empty(
        .singles,
        above: _aboveNoSingles,
        reason: overview.albums.isEmpty
            ? null
            : 'Every track of ${header.name} is on an album.',
      )
    else
      Padding(
        padding: const EdgeInsets.only(
          left: ArtistSectionHeading.reach,
          top: _aboveSingles,
        ),
        child: _OneLine(
          cardWidth: measures.singleWidth,
          gap: _singleGap,
          cards: [
            for (final single in overview.singles)
              KeyedSubtree(
                key: keyOf(.singles, single.id),
                child: state.singleCard(single, commands, hasMore: true),
              ),
          ],
        ),
      ),
  ];
}

/// The first of the [cards], as many as fit beside each other, one at least.
class _OneLine extends StatelessWidget {
  const _OneLine({
    required this.cardWidth,
    required this.gap,
    required this.cards,
  });

  final double cardWidth;
  final double gap;
  final List<Widget> cards;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, room) {
      final line = CoverLine.fixed(room.maxWidth, cover: cardWidth, gap: gap);
      return Row(
        crossAxisAlignment: .start,
        spacing: gap,
        children: [
          for (final card in cards.take(line.count))
            SizedBox(width: cardWidth, child: card),
        ],
      );
    },
  );
}
