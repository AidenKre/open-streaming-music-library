import 'package:flutter/widgets.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/album/view/album_head_parts.dart';
import 'package:frontend/features/album/view/album_wide_measures.dart';
import 'package:frontend/ui/common/buttons_beside_texts.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/reason_line.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// All that plays or queues the album, and '...'.
class AlbumPlayButtons extends StatelessWidget {
  const AlbumPlayButtons(this.state, this.measures, this.commands, {super.key});

  final AlbumState state;
  final AlbumWideMeasures measures;
  final AlbumCommands commands;

  @override
  Widget build(BuildContext context) {
    final (:play, :shuffle, :playNext, :queue, :gap) = measures.buttons;
    return Column(
      crossAxisAlignment: .start,
      spacing: context.osml.space(.sm),
      children: [
        Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            _sized(
              play,
              _button(
                'Play',
                spokenLabel: 'Play album',
                kind: .primary,
                sign: .play,
                onTap: commands.pressPlay,
              ),
            ),
            _sized(
              shuffle,
              _button(
                'Shuffle',
                spokenLabel: 'Shuffle album',
                sign: .shuffle,
                onTap: commands.pressShuffle,
              ),
            ),
            _sized(
              playNext,
              _button('Play next', onTap: commands.pressPlayNext),
            ),
            _sized(queue, _button('+ Queue', onTap: commands.pressAddToQueue)),
            AlbumMoreButton(onTap: commands.pressMore),
          ],
        ),
        if (state.playOffReason case final reason?) ReasonLine(reason),
      ],
    );
  }

  /// [button] at least [width] pixels wide.
  Widget _sized(double width, Button button) => ConstrainedBox(
    constraints: BoxConstraints(
      minWidth: width,
      minHeight: albumButtonHeight,
      maxHeight: albumButtonHeight,
    ),
    child: button,
  );

  Button _button(
    String label, {
    String? spokenLabel,
    ButtonKind kind = .outlined,
    OsmlSign? sign,
    required VoidCallback onTap,
  }) => Button(
    label: label,
    spokenLabel: spokenLabel,
    kind: kind,
    sign: sign,
    enabled: state.canPlay,
    isBusy: state.isBusy,
    onTap: onTap,
  );
}

/// The line above the tracks: the download at the left, Refresh and Select at
/// the right or, where they have no room there, below.
class AlbumDownloadAndSelect extends StatelessWidget {
  const AlbumDownloadAndSelect(
    this.state,
    this.header,
    this.commands, {
    super.key,
  });

  final AlbumState state;
  final AlbumHeader header;
  final AlbumCommands commands;

  @override
  Widget build(BuildContext context) => ButtonsBesideTexts(
    place: (
      leastTexts: (state.offersDownload ? 300 : 120) * textScaleOf(context),
      gap: 8,
      textsEnd: 0,
      belowTexts: 0,
      isInMiddle: true,
    ),
    texts: AlbumDownloadLine(
      state,
      header: header,
      onDownload: commands.pressDownload,
    ),
    buttons: [state.refreshButton(commands), state.selectButton(commands)],
  );
}
