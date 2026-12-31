import 'package:flutter/widgets.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/select_bar.dart';

/// The bar of an album in select mode: how many of its tracks are selected, and
/// what plays or queues them. While none of them can play, which it gives the
/// reason of, or an action is under way, only Cancel is on.
class AlbumSelectBar extends StatelessWidget {
  const AlbumSelectBar(
    this.state,
    this.header,
    this.selection,
    this.commands, {
    super.key,
    required this.isWide,
  });

  final AlbumState state;
  final AlbumHeader header;
  final AlbumSelection selection;
  final AlbumCommands commands;
  final bool isWide;

  @override
  Widget build(BuildContext context) {
    final AlbumSelection(:count, :canPlay, :playOffReason) = selection;
    final isOn = canPlay && !state.isBusy;
    return SelectBar(
      count: count,
      secondLine: isWide ? 'Tracks on ${header.title}' : header.title,
      offReason: playOffReason,
      actions: [
        RowAction(
          label: 'Play',
          sign: .play,
          enabled: isOn,
          onTap: commands.pressPlay,
        ),
        RowAction(
          label: 'Play next',
          enabled: isOn,
          onTap: commands.pressPlayNext,
        ),
        RowAction(
          label: 'Queue',
          sign: .add,
          enabled: isOn,
          onTap: commands.pressAddToQueue,
        ),
      ],
      exit: .cancel,
      onExit: commands.pressSelect,
    );
  }
}
