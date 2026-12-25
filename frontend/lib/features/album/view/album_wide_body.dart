import 'package:flutter/widgets.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/album/view/album_facts.dart';
import 'package:frontend/features/album/view/album_facts_line.dart';
import 'package:frontend/features/album/view/album_head_parts.dart';
import 'package:frontend/features/album/view/album_wide_buttons.dart';
import 'package:frontend/features/album/view/album_wide_measures.dart';
import 'package:frontend/features/album/view/beside_staying_column.dart';
import 'package:frontend/features/album/view/head_above_list.dart';
import 'package:frontend/features/album/view/pulled_up.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/cover_plates.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';

/// The left margin of the cover.
const _coverLeft = 60.0;

/// So far the ground of a row reaches past what stands above it.
const _rowReach = 6.0;

/// An album on a wide layout, as one sliver: the column with the cover, and
/// beside it the names, the buttons and the [tracks].
class AlbumWideBody extends StatelessWidget {
  const AlbumWideBody(
    this.state, {
    super.key,
    required this.header,
    required this.commands,
    required this.aboveTracks,
    required this.tracks,
  });

  final AlbumState state;
  final AlbumHeader header;
  final AlbumCommands commands;

  /// Stands between the buttons and the [tracks], with the margins of those.
  final Widget aboveTracks;

  /// The slivers of the tracks.
  final List<Widget> tracks;

  @override
  Widget build(BuildContext context) {
    // It is asked at every scroll offset, and must build nothing anew there.
    final bodies = <AlbumWideMeasures, Widget>{};
    return SliverLayoutBuilder(
      builder: (_, page) {
        final measures = AlbumWideMeasures.of(page.crossAxisExtent);
        return bodies[measures] ??= _bodyIn(measures);
      },
    );
  }

  Widget _bodyIn(AlbumWideMeasures measures) => BesideStayingColumn(
    columnWidth: _coverLeft + measures.cover + measures.besideCover - _rowReach,
    column: _CoverColumn(header, measures, onArtist: commands.pressArtist),
    sliver: SliverPadding(
      padding: EdgeInsets.only(right: measures.right - _rowReach),
      sliver: SliverMainAxisGroup(
        slivers: [
          HeadAboveList(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _rowReach),
              child: Column(
                crossAxisAlignment: .stretch,
                children: [_head(measures), aboveTracks],
              ),
            ),
          ),
          ...tracks,
        ],
      ),
    ),
  );

  /// Its first line stands right of Back, above the top of the body.
  Widget _head(AlbumWideMeasures measures) => PulledUp(
    by: 26,
    child: Column(
      crossAxisAlignment: .stretch,
      children: [
        Builder(
          builder: (context) => Padding(
            padding: EdgeInsets.only(left: context.osml.space(.xxs)),
            child: SpacedCapitals('${state.tabName} · Album', ink: .secondInk),
          ),
        ),
        PulledUp(
          by: 2,
          child: AlbumNames(
            header,
            step: .displayLarge,
            artistStep: .title,
            overlap: 2.4,
          ),
        ),
        const SizedBox(height: 9.4),
        if (!state.isSelecting) ...[
          AlbumWidePlayRow(state, measures, commands),
          const SizedBox(height: 13),
        ],
        AboveAlbumRule(
          room: 14,
          child: AlbumDownloadAndSelect(state, header, commands),
        ),
      ],
    ),
  );
}

/// The cover, its facts and the way to the artist.
class _CoverColumn extends StatelessWidget {
  const _CoverColumn(this.header, this.measures, {required this.onArtist});

  final AlbumHeader header;
  final AlbumWideMeasures measures;
  final VoidCallback onArtist;

  static const _aboveCover = 6.0;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: _coverLeft, top: _aboveCover),
    child: Column(
      crossAxisAlignment: .start,
      children: [
        SizedBox(
          width: measures.cover,
          child: CoverPlates(reach: 0.9, child: AlbumCover(header.coverArtId)),
        ),
        const SizedBox(height: 36),
        Padding(
          padding: EdgeInsets.only(left: context.osml.space(.xxs)),
          child: SizedBox(
            width: measures.cover + 26,
            child: Column(
              crossAxisAlignment: .start,
              children: [
                for (final facts in [header.collectionFacts, header.fileFacts])
                  if (facts.isNotEmpty) ...[
                    AlbumFactsLine(facts),
                    const SizedBox(height: 4),
                  ],
                const SizedBox(height: 2),
                const AlbumFactsEnd(height: 18),
                SizedBox(
                  height: albumButtonHeight,
                  child: Button(
                    label: 'Go to artist',
                    size: .small,
                    sign: .artist,
                    onTap: onArtist,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
