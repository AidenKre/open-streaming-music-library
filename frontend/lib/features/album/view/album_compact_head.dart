import 'package:flutter/widgets.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/album/view/album_facts.dart';
import 'package:frontend/features/album/view/album_facts_line.dart';
import 'package:frontend/features/album/view/album_head_parts.dart';
import 'package:frontend/features/album/view/album_wide_measures.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_head_line.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';

/// The margins of all that stands on a compact album page.
const albumCompactLeft = 18.0;
const albumCompactRight = 16.0;

/// The header of an album below the wide class, from the cover to the line of
/// its tracks. The names and the buttons stand below the cover, and from the
/// medium class on beside a smaller one, so that a low window shows them too.
/// In select mode there are no buttons that play or download.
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
  static const _rightOfCover = albumCompactLeft - albumCompactRight;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(
      left: albumCompactLeft,
      right: albumCompactRight,
    ),
    child: Column(
      crossAxisAlignment: .stretch,
      children: [
        OsmlLayoutBuilder(
          builder: (context, layout) => layout.atLeast(.medium)
              ? _besideCover(context)
              : _belowCover(context),
        ),
        const SizedBox(height: 8),
        AboveAlbumRule(room: 3, child: _listLine),
      ],
    ),
  );

  Widget _belowCover(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      Padding(
        padding: const EdgeInsets.only(right: _rightOfCover),
        child: AlbumCover(header.coverArtId),
      ),
      const SizedBox(height: 10),
      ..._about(context),
    ],
  );

  Widget _besideCover(BuildContext context) {
    const measures = AlbumWideMeasures.narrow;
    return Row(
      crossAxisAlignment: .start,
      children: [
        SizedBox(width: measures.cover, child: AlbumCover(header.coverArtId)),
        SizedBox(width: measures.besideCover),
        Expanded(
          child: Column(
            crossAxisAlignment: .stretch,
            children: _about(context),
          ),
        ),
      ],
    );
  }

  /// The facts, the names and the buttons.
  List<Widget> _about(BuildContext context) => [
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
    AlbumNames(header, step: .displaySmall, artistStep: .body, overlap: 3.5),
    if (!state.isSelecting) ...[
      const SizedBox(height: 6),
      AlbumPlayRow(state, commands),
      const SizedBox(height: 10),
      AlbumDownloadLine(state, header, commands, isWide: false),
    ],
  ];

  Widget get _listLine => Row(
    spacing: 8,
    children: [
      Expanded(child: SpacedCapitals(header.trackLine, ink: .firstInk)),
      InHeadLine(child: state.refreshButton(commands)),
      InHeadLine(child: state.selectButton(commands)),
    ],
  );
}
