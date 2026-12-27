import 'package:flutter/widgets.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/artist/view/artist_head_parts.dart';
import 'package:frontend/features/artist/view/artist_rows.dart';
import 'package:frontend/features/artist/view/artist_section_heading.dart';
import 'package:frontend/features/artist/view/artist_wide_measures.dart';
import 'package:frontend/features/artist/view/artist_words.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';

/// The upper part of the overview on a wide layout, from the top of the page
/// on: the picture, the name, the numbers and the buttons, and at their right
/// the first tracks. A failed sync stands above all of it, below Back.
class ArtistWideHead extends StatelessWidget {
  const ArtistWideHead(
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

  /// The room for Back.
  static const _exitHeight = 66.0;

  /// Of what stands beside each other, from the top of the page on.
  static const _headingTop = 26.8;
  static const _capitalsTop = 40.0;
  static const _leastHeight = 258.0;

  /// As many tracks as have room beside the picture.
  static const _trackCount = 4;
  static const _trackHeight = 44.0;
  static const _afterNames = 8.0;
  static const _aboveTracks = 4.2;
  static const _aboveEmpty = 21.0;
  static const _emptyLeft = ArtistSectionHeading.reach + 2;
  static const _abovePlayRow = 14.0;

  /// So far a row goes on after what it says.
  static const _rowReach = 10.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, page) {
      final measures = ArtistWideMeasures.of(page.maxWidth);
      return Column(
        crossAxisAlignment: .stretch,
        children: [
          if (state.syncLine is! NoSyncLine)
            Padding(
              padding: EdgeInsets.only(
                left: measures.pictureLeft,
                top: _exitHeight,
                right: measures.right,
              ),
              child: state.syncLineView(commands),
            ),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _leastHeight),
            child: Row(
              crossAxisAlignment: .start,
              children: [
                _picture(measures),
                SizedBox(
                  width:
                      measures.tracksLeft -
                      ArtistSectionHeading.reach -
                      measures.textLeft,
                  child: _names(context, measures),
                ),
                Expanded(child: _tracks(measures)),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.only(
              left: artistWideLeft,
              right: measures.right,
            ),
            child: const Rule(color: .borderStrong, seed: 8),
          ),
        ],
      );
    },
  );

  Widget _picture(ArtistWideMeasures measures) => SizedBox(
    width: measures.textLeft,
    child: Padding(
      padding: EdgeInsets.only(
        left: measures.pictureLeft,
        top: measures.pictureTop,
      ),
      child: Align(
        alignment: .topLeft,
        heightFactor: 1,
        child: SizedBox.square(
          dimension: measures.picture,
          child: ItemCover(
            shape: .round,
            seed: header.name.length,
            child: Cover(
              header.coverArtId,
              shape: .round,
              seed: header.name.length,
            ),
          ),
        ),
      ),
    ),
  );

  Widget _names(BuildContext context, ArtistWideMeasures measures) {
    final inset = EdgeInsets.only(left: context.osml.space(.xxs));
    return Padding(
      padding: const EdgeInsets.only(top: _capitalsTop, right: _afterNames),
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          Padding(
            padding: inset,
            child: SpacedCapitals('${state.tabName} · Artist', ink: .secondInk),
          ),
          Display(header.name, step: measures.nameStep),
          SizedBox(height: measures.aboveTotals),
          Padding(
            padding: inset,
            child: _Totals(header.totals, isOnOneLine: measures == .roomy),
          ),
          SizedBox(height: _abovePlayRow - measures.aboveTotals),
          ArtistPlayRow(state, commands, what: 'artist', hasRefresh: true),
        ],
      ),
    );
  }

  Widget _tracks(ArtistWideMeasures measures) {
    final tracks = overview.tracks.take(_trackCount).toList();
    return Padding(
      padding: EdgeInsets.only(
        top: _headingTop,
        right: measures.right - _rowReach,
      ),
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          ArtistSectionHeading(
            .tracks,
            count: header.countOf(.tracks),
            isWide: true,
            onTap: tracks.isEmpty ? null : () => commands.setSection(.tracks),
          ),
          if (tracks.isEmpty)
            Padding(
              padding: const EdgeInsets.only(
                top: _aboveEmpty,
                left: _emptyLeft,
              ),
              child: EmptyArtistSection(
                .tracks,
                reason: state.isOffline
                    ? null
                    : 'Nothing by ${header.name} is in the library.',
              ),
            )
          else
            const SizedBox(height: _aboveTracks),
          for (final track in tracks)
            SizedBox(
              key: keyOf(.tracks, track.id),
              height: _trackHeight,
              child: state.trackRow(
                .tracks,
                track,
                commands,
                hasAlbumColumn: measures.hasAlbumColumn,
                isRuled: track != tracks.last,
              ),
            ),
        ],
      ),
    );
  }
}

/// The numbers of the artist: on one line, or two on each.
class _Totals extends StatelessWidget {
  const _Totals(this.totals, {required this.isOnOneLine});

  final List<String> totals;
  final bool isOnOneLine;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final body = osml.type(.body);
    if (isOnOneLine) {
      return Text(
        totals.join(' · '),
        style: body.copyWith(color: osml.color(.text)),
      );
    }
    return Column(
      crossAxisAlignment: .start,
      children: [
        Text(
          totals.take(2).join(' · '),
          style: body.copyWith(color: osml.color(.text)),
        ),
        Text(
          totals.skip(2).join(' · '),
          style: body.copyWith(color: osml.color(.textMuted)),
        ),
      ],
    );
  }
}
