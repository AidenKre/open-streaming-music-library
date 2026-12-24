import 'package:flutter/widgets.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/album/view/album_facts.dart';
import 'package:frontend/features/album/view/album_facts_line.dart';
import 'package:frontend/features/album/view/album_head_parts.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_head_line.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';

/// The margins of all that stands on a compact album page.
const albumCompactLeft = 18.0;
const albumCompactRight = 16.0;

/// The header of an album in one column, from the cover to the line of its
/// tracks.
class AlbumCompactHead extends StatelessWidget {
  const AlbumCompactHead(
    this.state, {
    super.key,
    required this.header,
    required this.commands,
  });

  final AlbumState state;
  final AlbumHeader header;
  final AlbumCommands commands;

  /// So much further than the other parts the cover stays from the right edge.
  static const _besideCover = albumCompactLeft - albumCompactRight;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(
      left: albumCompactLeft,
      right: albumCompactRight,
    ),
    child: Column(
      crossAxisAlignment: .stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: _besideCover),
          child: AlbumCover(header.coverArtId),
        ),
        const SizedBox(height: 10),
        Padding(
          padding: EdgeInsets.only(left: context.osml.space(.xxs)),
          child: Column(
            crossAxisAlignment: .stretch,
            spacing: 4,
            children: [
              AlbumFactsLine([...header.collectionFacts, ...header.fileFacts]),
              const AlbumFactsEnd(height: 4),
            ],
          ),
        ),
        AlbumNames(
          header,
          step: .displaySmall,
          artistStep: .body,
          overlap: 3.5,
        ),
        const SizedBox(height: 6),
        _playLine,
        const SizedBox(height: 10),
        AlbumDownloadLine(
          state,
          header: header,
          onDownload: commands.pressDownload,
        ),
        const SizedBox(height: 8),
        AboveAlbumRule(room: 3, child: _listLine),
      ],
    ),
  );

  Widget get _playLine => Row(
    crossAxisAlignment: .start,
    spacing: 12,
    children: [
      Flexible(
        child: PlayShuffleRow(
          playLabel: 'Play album',
          shuffleLabel: 'Shuffle album',
          enabled: state.canPlay,
          disabledBecause: state.playOffReason,
          isBusy: state.isBusy,
          onPlay: commands.pressPlay,
          onShuffle: commands.pressShuffle,
        ),
      ),
      AlbumMoreButton(onTap: commands.pressMore),
    ],
  );

  Widget get _listLine => Row(
    spacing: 8,
    children: [
      Expanded(child: SpacedCapitals(header.trackLine, ink: .firstInk)),
      InHeadLine(child: state.refreshButton(commands)),
      InHeadLine(child: state.selectButton(commands)),
    ],
  );
}
