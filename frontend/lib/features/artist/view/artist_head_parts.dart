import 'package:flutter/widgets.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/ui/common/downloaded_only_badge.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/refresh_button.dart';

extension ArtistHeadParts on ArtistState {
  RefreshButton refreshButton(ArtistCommands commands) =>
      RefreshButton(enabled: canRefresh, onRefresh: commands.pressRefresh);

  SyncLineView syncLineView(
    ArtistCommands commands, {
    EdgeInsets padding = EdgeInsets.zero,
  }) => SyncLineView(
    line: syncLine,
    padding: padding,
    onTryAgain: commands.pressRefresh,
    onOpenSettings: commands.pressSettings,
  );
}

/// Play and Shuffle for [what] the page shows, 'artist' or 'albums', and below
/// them, offline, that only downloads are shown.
class ArtistPlayRow extends StatelessWidget {
  const ArtistPlayRow(
    this.state,
    this.commands, {
    super.key,
    required this.what,
    this.hasRefresh = false,
  });

  final ArtistState state;
  final ArtistCommands commands;
  final String what;

  /// Whether the refresh button stands right of Shuffle, or below in less room.
  final bool hasRefresh;

  static const _aboveBadge = 10.0;

  /// What Play, Shuffle and Refresh need beside each other.
  static const _roomForAll = 312.0;
  static const _aboveRefresh = 4.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, room) {
      final isBeside = room.maxWidth >= _roomForAll;
      return Column(
        crossAxisAlignment: .start,
        children: [
          _buttons(hasRefresh: hasRefresh && isBeside),
          // Below them it does not make them narrower.
          if (hasRefresh && !isBeside)
            Padding(
              padding: const EdgeInsets.only(top: _aboveRefresh),
              child: SizedBox(height: 44, child: state.refreshButton(commands)),
            ),
          if (state.isOffline)
            const Padding(
              padding: EdgeInsets.only(top: _aboveBadge),
              child: DownloadedOnlyBadge(),
            ),
        ],
      );
    },
  );

  Widget _buttons({required bool hasRefresh}) => PlayShuffleRow(
    size: .artist,
    playLabel: 'Play $what',
    shuffleLabel: 'Shuffle $what',
    enabled: state.canPlay,
    disabledBecause: state.playOffReason,
    isBusy: state.isBusy,
    onPlay: commands.pressPlay,
    onShuffle: commands.pressShuffle,
    further: [
      if (hasRefresh) (width: 44, button: state.refreshButton(commands)),
    ],
  );
}
