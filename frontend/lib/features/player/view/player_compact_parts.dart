import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/now_playing_parts.dart';
import 'package:frontend/features/player/view/now_playing_texts.dart';
import 'package:frontend/features/player/view/player_marquees.dart';
import 'package:frontend/features/player/view/player_times_and_slider.dart';
import 'package:frontend/features/player/view/player_transport.dart';
import 'package:frontend/features/player/view/player_visualizer.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/ui/common/crossed_cover_place.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/marquee.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/tokens.dart';

const _margin = 22.0;

/// The cover, the title and the names of the [track], or that nothing plays,
/// with the [hint] below.
class PlayerCompactHead extends StatelessWidget {
  const PlayerCompactHead({super.key, required this.track, required this.hint});

  final PlayerTrack? track;
  final NothingPlayingHint? hint;

  static const _coverSize = 196.0;

  /// A title too long for the middle scrolls nearer to the edges.
  static const _besideNames = 18.0;
  static const _aboveCover = 8.0;
  static const _aboveTitle = 22.0;

  @override
  Widget build(BuildContext context) {
    final track = this.track;
    final names = joinKnownFacts([
      track?.artist,
      track?.album,
    ], separator: RowWords.betweenFacts);
    final osml = context.osml;
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        const SizedBox(height: _aboveCover),
        Center(
          child: SizedBox.square(
            dimension: _coverSize,
            child: track == null
                ? const CrossedCoverPlace(size: _coverSize)
                : NowPlayingCover(
                    track.coverArtId,
                    platesSeed: 4,
                    platesReach: 0.5,
                  ),
          ),
        ),
        const SizedBox(height: _aboveTitle),
        if (track == null)
          const Display(nothingPlayingTitle, step: .display, textAlign: .center)
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: _besideNames),
            child: Center(child: PlayerTitle(track.title, step: .display)),
          ),
        if (names != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: _besideNames),
            child: Center(
              child: Marquee(
                lines: [
                  MarqueeLine(
                    names,
                    style: osml
                        .type(.body)
                        .copyWith(color: osml.color(.textMuted)),
                  ),
                ],
              ),
            ),
          ),
        if (hint case final hint?)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: _margin),
            child: NowPlayingHint(hint, textAlign: .center),
          ),
      ],
    );
  }
}

/// The format of the [track], the picture of its sound, the times over the
/// slider, the transport and, for a track that this device cannot decode, what
/// plays in its place. A rule ends it.
class PlayerCompactControls extends StatelessWidget {
  const PlayerCompactControls({
    super.key,
    required this.track,
    required this.isLoading,
  });

  final PlayerTrack? track;
  final bool isLoading;

  static const _widest = 480.0;
  static const _aboveFormat = 3.0;
  static const _aboveTimes = 12.5;
  static const _aboveButtons = 5.0;
  static const _aboveRule = 9.0;
  static const _belowRule = 7.0;

  @override
  Widget build(BuildContext context) {
    final sentence = track?.unsupportedCodec;
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        const SizedBox(height: _aboveFormat),
        if (track != null) const _Format(),
        const Center(child: _Picture()),
        const SizedBox(height: _aboveTimes),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _widest),
            child: Column(
              crossAxisAlignment: .stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: _margin),
                  child: PlayerTimesAndSlider(
                    track: track,
                    isLoading: isLoading,
                  ),
                ),
                const SizedBox(height: _aboveButtons),
                const PlayerTransport(isWide: false),
                if (sentence != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: _margin),
                    child: PlayerCodecSentence(sentence),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: _aboveRule),
        const Padding(
          padding: PageMargins.compactFrames,
          child: Rule(color: .borderStrong, seed: 3),
        ),
        const SizedBox(height: _belowRule),
      ],
    );
  }
}

/// The picture of the sound, as wide as the controls below it.
class _Picture extends StatelessWidget {
  const _Picture();

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: PlayerCompactControls._widest),
    child: const Padding(
      padding: EdgeInsets.symmetric(horizontal: _margin),
      child: PlayerVisualizer(isWide: false),
    ),
  );
}

/// It keeps its room while the format is not known, so that the queue stays
/// where it is when that comes.
class _Format extends ConsumerWidget {
  const _Format();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final format = ref.watch(
      playerFactsProvider.select((facts) => facts.format),
    );
    return ExcludeSemantics(
      excluding: format == null,
      child: _CenteredLine(
        format ?? ' ',
        step: .detail,
        ink: .firstInk,
        weight: OsmlWeight.label,
      ),
    );
  }
}

class _CenteredLine extends StatelessWidget {
  const _CenteredLine(
    this.words, {
    required this.step,
    required this.ink,
    this.weight,
  });

  final String words;
  final OsmlType step;
  final OsmlColor ink;
  final FontWeight? weight;

  @override
  Widget build(BuildContext context) => Text(
    words,
    maxLines: 1,
    overflow: .ellipsis,
    textAlign: .center,
    style: context.osml
        .type(step)
        .copyWith(color: context.osml.color(ink), fontWeight: weight),
  );
}
