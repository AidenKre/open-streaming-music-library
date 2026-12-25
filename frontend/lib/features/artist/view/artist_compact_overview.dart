import 'package:flutter/widgets.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/artist/view/artist_head_parts.dart';
import 'package:frontend/features/artist/view/artist_rows.dart';
import 'package:frontend/features/artist/view/artist_section_heading.dart';
import 'package:frontend/features/artist/view/artist_words.dart';
import 'package:frontend/features/artist/view/singles_shelf.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// The overview below the name of the artist, on a layout that is not wide:
/// Play and Shuffle, the numbers, a shelf of the first albums and one of the
/// first singles, and the first tracks.
class ArtistCompactOverview extends StatelessWidget {
  const ArtistCompactOverview(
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

  static const _left = 18.0;
  static const _right = 16.0;
  static const _abovePlayRow = 2.0;
  static const _aboveTotals = 14.0;
  static const _aboveSections = 15.0;

  static const _albumWidth = 107.0;
  static const _albumsLeft = 15.0;
  static const _aboveAlbums = 4.0;
  static const _afterAlbums = 5.0;
  static const _aboveSingles = 9.0;
  static const _afterShelf = 19.0;

  static const _emptyLeft = 22.0;
  static const _aboveEmpty = 13.0;
  static const _belowEmpty = 15.0;
  static const _trackHeight = 50.0;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      Padding(
        padding: const EdgeInsets.only(
          left: _left,
          top: _abovePlayRow,
          right: _right,
        ),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            ArtistPlayRow(state, commands, what: 'artist', hasRefresh: true),
            const SizedBox(height: _aboveTotals),
            if (header.totals.isNotEmpty)
              Text(
                header.totals.join(' · '),
                style: context.osml
                    .type(.detail)
                    .copyWith(color: context.osml.color(.textMuted)),
              ),
            state.syncLineView(commands),
          ],
        ),
      ),
      const SizedBox(height: _aboveSections),
      ..._albums,
      ..._singles,
      ..._tracks,
    ],
  );

  Widget _heading(ArtistSection section, {required bool isEmpty}) => Padding(
    padding: const EdgeInsets.only(
      left: _left - ArtistSectionHeading.reach,
      right: _right,
    ),
    child: ArtistSectionHeading(
      section,
      count: header.countOf(section),
      isWide: false,
      onTap: isEmpty ? null : () => commands.setSection(section),
    ),
  );

  Widget _empty(ArtistSection section, {String? reason}) => Padding(
    padding: const EdgeInsets.only(
      left: _emptyLeft,
      top: _aboveEmpty,
      right: _right,
      bottom: _belowEmpty,
    ),
    child: EmptyArtistSection(
      section,
      // What is not downloaded could make it false.
      reason: state.isOffline ? null : reason,
    ),
  );

  List<Widget> get _albums {
    final albums = overview.albums;
    return [
      _heading(.albums, isEmpty: albums.isEmpty),
      if (albums.isEmpty)
        _empty(
          .albums,
          reason: overview.singles.isEmpty
              ? null
              : 'Its tracks have no album tag.',
        )
      else
        Padding(
          padding: const EdgeInsets.only(
            top: _aboveAlbums,
            bottom: _afterAlbums,
          ),
          child: SingleChildScrollView(
            scrollDirection: .horizontal,
            clipBehavior: .none,
            padding: const EdgeInsets.symmetric(horizontal: _albumsLeft),
            child: Row(
              crossAxisAlignment: .start,
              children: [
                for (final album in albums)
                  SizedBox(
                    key: keyOf(.albums, album.id),
                    width: _albumWidth,
                    child: state.albumCard(
                      album,
                      commands,
                      hasTrackCount: false,
                      hasMore: false,
                    ),
                  ),
              ],
            ),
          ),
        ),
    ];
  }

  List<Widget> get _singles {
    final singles = overview.singles;
    return [
      _heading(.singles, isEmpty: singles.isEmpty),
      if (singles.isEmpty)
        _empty(
          .singles,
          reason: overview.albums.isEmpty
              ? null
              : 'Every track is on an album.',
        )
      else
        Padding(
          padding: const EdgeInsets.only(
            top: _aboveSingles,
            bottom: _afterShelf,
          ),
          child: SinglesShelf(
            cards: [
              for (final single in singles)
                KeyedSubtree(
                  key: keyOf(.singles, single.id),
                  child: state.singleCard(single, commands, hasMore: false),
                ),
            ],
          ),
        ),
    ];
  }

  List<Widget> get _tracks => [
    _heading(.tracks, isEmpty: overview.tracks.isEmpty),
    if (overview.tracks.isEmpty) _empty(.tracks),
    for (final track in overview.tracks)
      ConstrainedBox(
        key: keyOf(.tracks, track.id),
        constraints: const BoxConstraints(minHeight: _trackHeight),
        child: state.trackRow(.tracks, track, commands),
      ),
  ];
}
