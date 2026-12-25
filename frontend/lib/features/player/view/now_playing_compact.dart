import 'package:flutter/widgets.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/now_playing_parts.dart';
import 'package:frontend/features/player/view/now_playing_texts.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/ui/common/crossed_cover_place.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// The [cover] with the [names] at its right.
class _CompactHead extends StatelessWidget {
  const _CompactHead({required this.cover, required this.names});

  final Widget cover;
  final Widget names;

  static const coverSize = 136.0;

  /// The cover is a little further in than the words above and below it.
  static const _coverLeft = 6.0;
  static const _aboveCover = 13.0;
  static const _besideCover = 34.0;

  /// The letters of a title have empty room of their own above them.
  static const _aboveNames = 7.2;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: .start,
    children: [
      Padding(
        padding: const EdgeInsets.only(
          left: _coverLeft,
          top: _aboveCover,
          right: _besideCover,
        ),
        child: SizedBox.square(dimension: coverSize, child: cover),
      ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(top: _aboveNames),
          child: names,
        ),
      ),
    ],
  );
}

/// The current [track] on a layout below the wide class.
class NowPlayingCompact extends StatelessWidget {
  const NowPlayingCompact(this.state, this.track, {super.key});

  final PlayerState state;
  final PlayerTrack track;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      NowPlayingCaption(length: track.length),
      _CompactHead(
        cover: NowPlayingCover(
          track.coverArtId,
          platesSeed: 4,
          platesReach: 0.42,
        ),
        names: Column(
          crossAxisAlignment: .start,
          children: [
            NowPlayingTitle(track.title, step: .display),
            const SizedBox(height: 6.3),
            if (track.artist case final artist?) ...[
              NowPlayingArtist(artist, step: .body),
              const SizedBox(height: 2),
            ],
            if (namesAlbum(track.album)) NowPlayingDetail(track.album),
          ],
        ),
      ),
      const SizedBox(height: 16),
      NowPlayingDetail.source(state),
      const SizedBox(height: 10),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: context.osml.space(.xxs)),
        child: NowPlayingLine(state),
      ),
      const SizedBox(height: 14),
      NowPlayingButtons(
        playing: state.playing,
        openPlayerWidth: 188,
        spacing: 12,
      ),
    ],
  );
}

/// Nothing playing on a layout below the wide class, with the [hint] below.
class NothingPlayingCompact extends StatelessWidget {
  const NothingPlayingCompact(this.hint, {super.key});

  final NothingPlayingHint? hint;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      SizedBox(height: NowPlayingCaption.heightAt(context)),
      const _CompactHead(
        cover: CrossedCoverPlace(size: _CompactHead.coverSize),
        names: Display(nothingPlayingTitle, step: .display),
      ),
      if (hint case final hint?) ...[
        // Clear of the crop marks.
        const SizedBox(height: 26),
        NowPlayingHint(hint),
      ],
    ],
  );
}
