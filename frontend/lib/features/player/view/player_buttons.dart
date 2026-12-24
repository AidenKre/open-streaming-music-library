import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';

/// The buttons of a player bar while a track plays or is paused, their middles
/// [apart] pixels from each other.
class PlayerButtons extends ConsumerWidget {
  const PlayerButtons({
    super.key,
    required this.apart,
    required this.hasShuffleAndRepeat,
  });

  final double apart;
  final bool hasShuffleAndRepeat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerStateProvider);
    final commands = ref.watch(playerCommandsProvider);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasShuffleAndRepeat)
          _button(
            .shuffle,
            'Shuffle',
            commands.toggleShuffle,
            isOn: player.shuffleOn,
          ),
        _button(.previous, 'Previous track', commands.skipPrevious),
        if (player.playing)
          _button(.pause, 'Pause', commands.togglePlayPause)
        else
          _button(.play, 'Play', commands.togglePlayPause),
        _button(.next, 'Next track', commands.skipNext),
        if (hasShuffleAndRepeat)
          _button(
            .repeat,
            switch (player.repeatMode) {
              .off => 'Repeat',
              .all => 'Repeat all',
              .one => 'Repeat one',
            },
            commands.cycleRepeat,
            isOn: player.repeatMode != QueueRepeatMode.off,
          ),
      ],
    );
  }

  Widget _button(
    OsmlSign sign,
    String label,
    VoidCallback onTap, {
    bool? isOn,
  }) => SizedBox(
    width: apart,
    height: 44,
    child: RoundButton(
      sign: sign,
      label: label,
      size: .small,
      isOn: isOn,
      onTap: onTap,
    ),
  );
}
