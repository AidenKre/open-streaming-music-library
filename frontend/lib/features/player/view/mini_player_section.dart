import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/painted_apart.dart';
import 'package:frontend/features/player/view/player_buttons.dart';
import 'package:frontend/features/player/view/player_names.dart';
import 'package:frontend/features/player/view/player_track_press.dart';
import 'package:frontend/models/seekable_length.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/printed_line.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The player above the tabs of a frame below the wide class: 56 pixels high at
/// a text scale of 1 and higher with larger text, and as wide as its room.
///
/// While a track plays or is paused it has, from the left, the cover, the title
/// over the artist, and the buttons Previous track, Play or Pause, and Next
/// track. In a room of 480 pixels or more Shuffle stands before them and Repeat
/// after them. A line along the top edge shows how far the track is; it looks
/// unknown while the length is not known.
///
/// While nothing plays it says so in the line of the title, with the short
/// words of the hint below if there is one. The place of the cover and the line
/// are empty, and nothing can be pressed.
///
/// An artist that is not known is left out. A title or an artist too long for
/// its room scrolls, both on one timeline.
///
/// A screen reader finds the line as 'Position'; an empty one it skips. Repeat
/// is called 'Repeat all' and 'Repeat one' while it does that.
class MiniPlayerSection extends ConsumerWidget {
  const MiniPlayerSection({super.key, required this.onOpenPlayer});

  /// Called for a tap on the cover, the names or the free room up to the
  /// buttons.
  final VoidCallback onOpenPlayer;

  /// From the top edge to the middle of the line, below which all else stands.
  static const _lineMiddle = 3.0;
  static const _lineHeight = 12.0;

  static const _side = 16.0;
  static const _cover = 40.0;

  /// The narrowest room with Shuffle and Repeat.
  static const _roomForAllButtons = 480.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final PlayerState(:track, :nothingPlayingHint) = ref.watch(
      playerStateProvider,
    );
    return OsmlTextScaleCap(
      child: Builder(
        builder: (context) => SizedBox(
          height: math.max(56, 18 + PlayerNames.heightAt(context)),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: _side,
                right: _side,
                top: _lineMiddle - _lineHeight / 2,
                height: _lineHeight,
                child: track == null
                    ? const PrintedLine(value: 0, look: .fine)
                    : PaintedApart(child: _TrackLine(length: track.length)),
              ),
              Positioned.fill(
                top: _lineMiddle,
                child: track == null
                    ? _nothingPlaying(nothingPlayingHint)
                    : _playing(track),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _nothingPlaying(NothingPlayingHint? hint) => _beside(
    const CoverPlaceholder(),
    PlayerNames(nothingPlayingTitle, below: hint?.short, belowStep: .detail),
    after: _side,
  );

  Widget _playing(PlayerTrack track) => LayoutBuilder(
    builder: (_, room) => Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: PlayerTrackPress(
            onOpenPlayer: onOpenPlayer,
            child: _beside(
              Cover(track.coverArtId),
              PlayerNames(track.title, below: track.artist, belowStep: .detail),
              after: 4,
            ),
          ),
        ),
        PlayerButtons(
          size: .miniPlayer,
          apart: 44,
          hasShuffleAndRepeat: room.maxWidth >= _roomForAllButtons,
        ),
        const SizedBox(width: _side),
      ],
    ),
  );

  Widget _beside(Widget cover, Widget names, {required double after}) => Row(
    children: [
      const SizedBox(width: _side),
      SizedBox.square(dimension: _cover, child: cover),
      const SizedBox(width: 10),
      Expanded(child: names),
      SizedBox(width: after),
    ],
  );
}

/// How far a track of [length] is.
class _TrackLine extends ConsumerWidget {
  const _TrackLine({required this.length});

  /// Null while it is unknown.
  final Duration? length;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final position = ref.watch(playerPositionProvider);
    return ProgressBar(
      label: 'Position',
      value: partOfTrack(position, length),
      look: .fine,
    );
  }
}
