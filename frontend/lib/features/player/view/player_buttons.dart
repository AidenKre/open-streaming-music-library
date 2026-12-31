import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';

enum _Control { shuffle, previous, playOrPause, next, repeat }

typedef _Shown = ({
  bool hasTrack,
  bool playing,
  bool shuffleOn,
  QueueRepeatMode repeatMode,
});

/// The buttons of the player, their middles [apart] pixels from each other.
/// They are off while there is no track.
class PlayerButtons extends ConsumerWidget {
  const PlayerButtons({
    super.key,
    required this.size,
    required this.apart,
    required this.hasShuffleAndRepeat,
    this.largestRingScale = double.infinity,
  });

  final RoundButtonSize size;
  final double apart;
  final bool hasShuffleAndRepeat;

  /// See [RoundButton.largestRingScale].
  final double largestRingScale;

  /// How wide the buttons are together.
  static double widthOf({
    required double apart,
    required bool hasShuffleAndRepeat,
  }) => apart * _shown(hasShuffleAndRepeat: hasShuffleAndRepeat).length;

  /// From the left.
  static List<_Control> _shown({required bool hasShuffleAndRepeat}) => [
    if (hasShuffleAndRepeat) .shuffle,
    .previous,
    .playOrPause,
    .next,
    if (hasShuffleAndRepeat) .repeat,
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Not the rest of the state: the volume changes all along a drag.
    final player = ref.watch(
      playerStateProvider.select<_Shown>(
        (player) => (
          hasTrack: player.track != null,
          playing: player.playing,
          shuffleOn: player.shuffleOn,
          repeatMode: player.repeatMode,
        ),
      ),
    );
    final commands = ref.watch(playerCommandsProvider);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final control in _shown(hasShuffleAndRepeat: hasShuffleAndRepeat))
          SizedBox(
            width: apart,
            height: 44,
            child: _button(control, player, commands),
          ),
      ],
    );
  }

  Widget _button(_Control control, _Shown player, PlayerCommands commands) {
    final (
      OsmlSign sign,
      String label,
      VoidCallback onTap,
      bool? isOn,
    ) = switch (control) {
      .shuffle => (
        .shuffle,
        'Shuffle',
        commands.toggleShuffle,
        player.shuffleOn,
      ),
      .previous => (.previous, 'Previous track', commands.skipPrevious, null),
      .playOrPause when player.playing => (
        .pause,
        'Pause',
        commands.togglePlayPause,
        null,
      ),
      .playOrPause => (.play, 'Play', commands.togglePlayPause, null),
      .next => (.next, 'Next track', commands.skipNext, null),
      .repeat => (
        .repeat,
        switch (player.repeatMode) {
          .off => 'Repeat',
          .all => 'Repeat all',
          .one => 'Repeat one',
        },
        commands.cycleRepeat,
        player.repeatMode != QueueRepeatMode.off,
      ),
    };
    return RoundButton(
      sign: sign,
      label: label,
      size: size,
      isOn: isOn,
      enabled: player.hasTrack,
      largestRingScale: largestRingScale,
      onTap: onTap,
    );
  }
}
