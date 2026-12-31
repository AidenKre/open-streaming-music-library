import 'package:flutter/widgets.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/album/view/album_head_parts.dart';
import 'package:frontend/features/album/view/album_wide_measures.dart';
import 'package:frontend/ui/common/buttons_beside_texts.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// All that plays or queues the album, and '...'.
class AlbumWidePlayRow extends StatelessWidget {
  const AlbumWidePlayRow(this.state, this.measures, this.commands, {super.key});

  final AlbumState state;
  final AlbumWideMeasures measures;
  final AlbumCommands commands;

  @override
  Widget build(BuildContext context) => AlbumPlayRow(
    state,
    commands,
    beforeMore: [
      (
        width: measures.playNext,
        button: _button('Play next', onTap: commands.pressPlayNext),
      ),
      (
        width: measures.queue,
        button: _button('+ Queue', onTap: commands.pressAddToQueue),
      ),
    ],
  );

  Button _button(String label, {required VoidCallback onTap}) => Button(
    label: label,
    enabled: state.canPlay,
    isBusy: state.isBusy,
    onTap: onTap,
  );
}

/// The line above the tracks: the downloads at the left, Refresh and Select at
/// the right or, where they have no room there, below. In select mode the
/// downloads are gone.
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

  /// The room that the downloads need at the plain text size.
  double get _leastDownloads {
    if (state.isSelecting) return 0;
    return switch ((state.offersDeleteDownloads, state.offersDownload)) {
      (true, true) => 510,
      (true, false) => 350,
      (false, true) => 300,
      (false, false) => 120,
    };
  }

  @override
  Widget build(BuildContext context) => ButtonsBesideTexts(
    place: (
      leastTexts: _leastDownloads * textScaleOf(context),
      gap: 8,
      textsEnd: 0,
      belowTexts: 0,
      isInMiddle: false,
    ),
    texts: state.isSelecting
        ? const SizedBox.shrink()
        : AlbumDownloadLine(state, header, commands, isWide: true),
    buttons: [state.refreshButton(commands), state.selectButton(commands)],
  );
}
