import 'package:flutter/widgets.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/now_playing_parts.dart';
import 'package:frontend/features/player/view/now_playing_texts.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/ui/common/crossed_cover_place.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The [cover] with the [album] below it, and [beside] at the right.
class _WideBody extends StatelessWidget {
  const _WideBody({required this.cover, this.album, required this.beside});

  final Widget cover;

  /// Null for none and while it is unknown.
  final String? album;
  final List<Widget> beside;

  static const coverSize = 236.0;
  static const _aboveCaption = 4.0;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: .start,
    children: [
      SizedBox(
        width: coverSize,
        child: Column(
          crossAxisAlignment: .start,
          children: [
            SizedBox.square(dimension: coverSize, child: cover),
            if (namesAlbum(album)) ...[
              const SizedBox(height: 36),
              NowPlayingDetail(album),
            ],
          ],
        ),
      ),
      const SizedBox(width: 52),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(top: _aboveCaption),
          child: Column(crossAxisAlignment: .stretch, children: beside),
        ),
      ),
    ],
  );
}

/// The current [track] on a wide layout.
class NowPlayingWide extends StatelessWidget {
  const NowPlayingWide(this.state, this.track, {super.key});

  final PlayerState state;
  final PlayerTrack track;

  static const _besideButton = 14.0;

  @override
  Widget build(BuildContext context) => _WideBody(
    cover: NowPlayingCover(track.coverArtId, platesSeed: 23, platesReach: 0.8),
    album: track.album,
    beside: [
      Padding(
        padding: EdgeInsets.only(left: context.osml.space(.xxs)),
        child: NowPlayingCaption(length: track.length),
      ),
      PulledUp(by: 1, child: NowPlayingTitle(track.title, step: .displayLarge)),
      if (track.artist case final artist?)
        PulledUp(
          by: 6.4 * textScaleOf(context),
          child: NowPlayingArtist(artist, step: .title),
        ),
      const SizedBox(height: 3),
      NowPlayingDetail.source(state),
      const SizedBox(height: 8.4),
      Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(width: 420, child: NowPlayingLine(state)),
      ),
      const SizedBox(height: 16),
      NowPlayingButtons(
        playing: state.playing,
        openPlayerWidth: 176,
        spacing: _besideButton,
      ),
      const SizedBox(height: 18),
      NowPlayingDetail.next(state.next),
      const SizedBox(height: 8),
      NowPlayingGoTo(track, spacing: _besideButton),
    ],
  );
}

/// Nothing playing on a wide layout, with the [hint] under the words.
class NothingPlayingWide extends StatelessWidget {
  const NothingPlayingWide(this.hint, {super.key});

  final NothingPlayingHint? hint;

  @override
  Widget build(BuildContext context) => _WideBody(
    cover: const CrossedCoverPlace(size: _WideBody.coverSize),
    beside: [
      SizedBox(height: NowPlayingCaption.heightAt(context)),
      const Display(nothingPlayingTitle, step: .displayLarge),
      if (hint case final hint?) NowPlayingHint(hint),
    ],
  );
}
