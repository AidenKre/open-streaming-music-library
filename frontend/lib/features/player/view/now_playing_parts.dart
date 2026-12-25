import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/motion_steps.dart';
import 'package:frontend/features/player/view/player_track_line.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/button_lines.dart';
import 'package:frontend/ui/design/cover_plates.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// The cover of the current track, as wide as its room, on plates that move
/// under it.
class NowPlayingCover extends StatelessWidget {
  const NowPlayingCover(
    this.coverArtId, {
    super.key,
    required this.platesSeed,
    required this.platesReach,
  });

  final int? coverArtId;

  /// Picks the characters of the plates.
  final int platesSeed;

  /// How far the plates stand out from the cover.
  final double platesReach;

  @override
  Widget build(BuildContext context) {
    final cover = RepaintBoundary(
      child: ItemCover(tapeInk: .secondInk, seed: 4, child: Cover(coverArtId)),
    );
    return RepaintBoundary(
      child: AspectRatio(
        aspectRatio: 1,
        child: MotionSteps(
          step: const Duration(milliseconds: 100),
          builder: (_, time) => CoverPlates(
            seed: platesSeed,
            reach: platesReach,
            phase: time == null
                ? null
                : time.inMicroseconds / CoverPlates.loop.inMicroseconds % 1,
            child: cover,
          ),
        ),
      ),
    );
  }
}

/// How far the track is, with a handle that cannot be dragged.
class NowPlayingLine extends StatelessWidget {
  const NowPlayingLine(this.state, {super.key});

  final PlayerState state;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 12,
    child: PlayerTrackLine(
      length: state.loading ? null : state.track?.length,
      look: .thin,
      handleInk: context.osml.color(.text),
    ),
  );
}

/// Pause or Play, and Open player.
class NowPlayingButtons extends ConsumerWidget {
  const NowPlayingButtons({
    super.key,
    required this.playing,
    required this.openPlayerWidth,
    required this.spacing,
  });

  final bool playing;
  final double openPlayerWidth;
  final double spacing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final commands = ref.watch(playerCommandsProvider);
    return ButtonLines.fromLeft(
      widths: [150, openPlayerWidth],
      spacing: spacing,
      children: [
        _low(
          Button(
            label: playing ? 'Pause' : 'Play',
            kind: .primary,
            sign: playing ? .pause : .play,
            onTap: commands.togglePlayPause,
          ),
        ),
        _low(
          Button(
            label: 'Open player',
            sign: .up,
            onTap: commands.pressNowPlaying,
          ),
        ),
      ],
    );
  }
}

/// The ways to the album and the artist of [track], those there are.
class NowPlayingGoTo extends ConsumerWidget {
  const NowPlayingGoTo(this.track, {super.key, required this.spacing});

  final PlayerTrack track;
  final double spacing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final commands = ref.watch(playerCommandsProvider);
    final buttons = [
      if (track.canGoToAlbum)
        (
          width: 147.0,
          button: Button(
            label: 'Go to album',
            size: .small,
            sign: .album,
            onTap: commands.pressGoToAlbum,
          ),
        ),
      if (track.canGoToArtist)
        (
          width: 155.2,
          button: Button(
            label: 'Go to artist',
            size: .small,
            sign: .artist,
            onTap: commands.pressGoToArtist,
          ),
        ),
    ];
    if (buttons.isEmpty) return const SizedBox.shrink();
    return ButtonLines.fromLeft(
      widths: [for (final (:width, button: _) in buttons) width],
      spacing: spacing,
      children: [for (final (width: _, :button) in buttons) _low(button)],
    );
  }
}

/// [button] at the height of its frame. Its touch target would be higher and
/// move what stands below.
Widget _low(Button button) => SizedBox(height: 44, child: button);
