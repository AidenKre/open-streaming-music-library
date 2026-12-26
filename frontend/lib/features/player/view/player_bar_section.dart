import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/painted_apart.dart';
import 'package:frontend/features/player/view/player_buttons.dart';
import 'package:frontend/features/player/view/player_names.dart';
import 'package:frontend/features/player/view/player_seek_line.dart';
import 'package:frontend/features/player/view/player_track_press.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/playing_bars.dart';
import 'package:frontend/ui/design/printed_line.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The controls of the player in the bottom bar of a wide frame. It fills the
/// place it is given.
///
/// While a track plays or is paused it has, from the left, the cover, the title
/// over the artist, moving bars while it plays, the position, a slider, the
/// length, and the buttons Shuffle, Previous track, Play or Pause, Next track
/// and Repeat. In a narrower place the title and the slider get less room.
///
/// The position follows a finger on the slider, and the player is sent there
/// once, when the finger lets go. An arrow key moves it by 5 seconds.
///
/// While nothing plays it says so in the line of the title, with the sentence
/// of the hint below if there is one. The place of the cover and the line are
/// empty, and nothing can be pressed.
///
/// An artist or a length that is not known is left out; without a length the
/// slider looks unknown and cannot be moved. A title or an artist too long for
/// its room scrolls, both on one timeline.
///
/// A screen reader finds the slider as 'Position' and hears '1:48 of 4:12'; an
/// empty line it skips. Repeat is called 'Repeat all' and 'Repeat one' while it
/// does that.
class PlayerBarSection extends ConsumerWidget {
  const PlayerBarSection({super.key, required this.onOpenPlayer});

  /// Called for a tap on the cover, the title or the artist.
  final VoidCallback onOpenPlayer;

  static const _beforeCover = 2.0;
  static const _cover = 40.0;
  static const _beforeNames = 14.0;
  static const _beforeBars = 9.0;
  static const _beforePosition = 11.0;
  static const _beforeButtons = 15.0;
  static const _buttonsApart = 46.0;
  static const _afterButtons = 1.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final PlayerState(:track, :nothingPlayingHint, :playing) = ref.watch(
      playerStateProvider,
    );
    return OsmlTextScaleCap(
      child: LayoutBuilder(
        builder: (context, room) => track == null
            ? _nothingPlaying(context, nothingPlayingHint, room.maxWidth)
            : _playing(context, track, room.maxWidth, isPlaying: playing),
      ),
    );
  }

  Widget _nothingPlaying(
    BuildContext context,
    NothingPlayingHint? hint,
    double width,
  ) => Row(
    children: [
      ..._coverPlace(const CoverPlaceholder()),
      // Wide enough for the longest sentence, but for the largest text in the
      // narrowest bar.
      SizedBox(
        width: math.min(464 * textScaleOf(context), 0.6 * width),
        child: PlayerNames(
          nothingPlayingTitle,
          below: hint?.sentence,
          belowStep: .detail,
        ),
      ),
      const Expanded(flex: 300, child: PrintedLine(value: 0, look: .thin)),
      const Spacer(flex: 216),
    ],
  );

  Widget _playing(
    BuildContext context,
    PlayerTrack track,
    double width, {
    required bool isPlaying,
  }) {
    final buttonsWidth = PlayerButtons.widthOf(
      apart: _buttonsApart,
      hasShuffleAndRepeat: true,
    );
    final afterCover =
        width -
        (_beforeCover + _cover + _beforeNames) -
        (_beforeButtons + buttonsWidth + _afterButtons);
    final seekWidth = _seekWidth(context, track.length, afterCover);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: PlayerTrackPress(
            onOpenPlayer: onOpenPlayer,
            child: _buildTrack(
              context,
              track,
              math.max(0, afterCover - seekWidth - _beforePosition),
              isPlaying: isPlaying,
            ),
          ),
        ),
        const SizedBox(width: _beforePosition),
        SizedBox(
          width: seekWidth,
          child: PaintedApart(child: PlayerSeekLine(track: track)),
        ),
        const SizedBox(width: _beforeButtons),
        const PlayerButtons(
          size: .small,
          apart: _buttonsApart,
          hasShuffleAndRepeat: true,
        ),
        const SizedBox(width: _afterButtons),
      ],
    );
  }

  /// How much of [room] the line of the position gets; the names get the rest.
  /// In a narrow place the line gives up more than they do, to leave them
  /// [PlayerNames.leastWidthAt], until the slider is as short as it can be.
  double _seekWidth(BuildContext context, Duration? length, double room) {
    final besideNames =
        room - _beforePosition - PlayerNames.leastWidthAt(context);
    return math.min(
      math.max(0, room - _beforePosition),
      math.max(
        math.min((room - 52) * 5 / 7, besideNames),
        PlayerSeekLine.leastWidthAt(context, length: length),
      ),
    );
  }

  static double _barsRoom(BuildContext context) =>
      _beforeBars + PlayingBars.widthAt(context);

  /// The cover, and in [room] the names with the bars at their right. The names
  /// leave the room of the bars also while those are away; the bars are away
  /// where the names would have too little room.
  Widget _buildTrack(
    BuildContext context,
    PlayerTrack track,
    double room, {
    required bool isPlaying,
  }) {
    final besideBars = room - _barsRoom(context);
    final hasBars = besideBars >= PlayerNames.leastWidthAt(context);
    return Row(
      children: [
        ..._coverPlace(Cover(track.coverArtId)),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: hasBars ? besideBars : room),
          child: PlayerNames(
            track.title,
            below: track.artist,
            belowStep: .body,
          ),
        ),
        if (isPlaying && hasBars) ...[
          const SizedBox(width: _beforeBars),
          // They end at the middle of the bar.
          Transform.translate(
            offset: Offset(0, -PlayingBars.heightAt(context) / 2),
            child: const PlayingBars(),
          ),
        ],
      ],
    );
  }

  List<Widget> _coverPlace(Widget cover) => [
    const SizedBox(width: _beforeCover),
    SizedBox.square(dimension: _cover, child: cover),
    const SizedBox(width: _beforeNames),
  ];
}
