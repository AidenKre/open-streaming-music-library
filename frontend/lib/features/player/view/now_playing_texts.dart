import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/motion_steps.dart';
import 'package:frontend/features/player/view/painted_apart.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/seekable_length.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The title of the current track in at most two lines. Its second print slips
/// where things may move.
class NowPlayingTitle extends StatelessWidget {
  const NowPlayingTitle(
    this.title, {
    super.key,
    required this.step,
    this.textAlign = .start,
  });

  final String title;
  final OsmlType step;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: MotionSteps(
      step: TitleSlip.hold,
      builder: (_, time) => Display(
        title,
        step: step,
        textAlign: textAlign,
        maxLines: 2,
        slip: time == null ? .none : TitleSlip.at(time),
      ),
    ),
  );
}

/// The artist, in the letters of [step].
class NowPlayingArtist extends StatelessWidget {
  const NowPlayingArtist(this.name, {super.key, required this.step});

  final String name;
  final OsmlType step;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(left: context.osml.space(.xxs)),
    child: NowPlayingArtistLetters(name, step: step),
  );
}

/// The letters of an artist's name, cut where they are too long.
class NowPlayingArtistLetters extends StatelessWidget {
  const NowPlayingArtistLetters(this.name, {super.key, required this.step});

  final String name;
  final OsmlType step;

  @override
  Widget build(BuildContext context) => Text(
    name,
    maxLines: 1,
    overflow: .ellipsis,
    style: context.osml
        .type(step)
        .copyWith(
          color: context.osml.color(.text),
          fontWeight: const FontWeight(520),
        ),
  );
}

/// One line of small muted words. Without [words] its room stays empty.
class NowPlayingDetail extends StatelessWidget {
  const NowPlayingDetail(this.words, {super.key});

  /// Where the track of [state] comes from: 'From album: Salt and Signal  ·
  /// shuffled', or that the user added it.
  NowPlayingDetail.source(PlayerState state, {super.key})
    : words = _sourceWords(state);

  /// 'Next: Glass Harbour  ·  Halcyon Pier'.
  NowPlayingDetail.next(NextTrack? next, {super.key})
    : words = _nextWords(next);

  final String? words;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    excluding: words == null,
    // An empty text is less high than a line of letters.
    child: _SmallWords(words ?? ' ', maxLines: 1),
  );
}

/// Null while it is not known.
String? _sourceWords(PlayerState state) {
  if (state.addedByHand) return 'Added by you';
  final (:name, :order) = _originOf(state);
  return name == null ? null : 'From $name${RowWords.betweenFacts}$order';
}

/// 'Now playing · from album: Salt and Signal, shuffled', or that the user
/// added the track of [state]. What is not known is left out.
String nowPlayingFrom(PlayerState state) {
  final (:name, :order) = _originOf(state);
  return [
    'Now playing',
    if (state.addedByHand)
      'added by you'
    else if (name != null)
      'from $name, $order',
  ].join(' · ');
}

({String? name, String order}) _originOf(PlayerState state) => (
  name: switch (state.source) {
    null => null,
    AlbumOrigin(:final name) => 'album: $name',
    ArtistOrigin(:final name) => 'artist: $name',
    LibraryOrigin(:final name) => name,
  },
  order: queueOrderName(isShuffled: state.shuffleOn),
);

String? _nextWords(NextTrack? next) => next == null
    ? null
    : 'Next: ${[next.title, ?next.artist].join(RowWords.betweenFacts)}';

/// The sentence that says why nothing plays.
class NowPlayingHint extends StatelessWidget {
  const NowPlayingHint(this.hint, {super.key, this.textAlign});

  final NothingPlayingHint hint;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) =>
      _SmallWords(hint.sentence, textAlign: textAlign);
}

/// Says below the transport that this device cannot decode the current track.
class PlayerCodecSentence extends StatelessWidget {
  const PlayerCodecSentence(this.codec, {super.key});

  final String codec;

  static const _above = 10.0;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: _above),
    child: _SmallWords(unsupportedCodecExplanation(codec), textAlign: .center),
  );
}

/// The small muted letters of [words], in at most [maxLines] lines.
class _SmallWords extends StatelessWidget {
  const _SmallWords(this.words, {this.maxLines, this.textAlign});

  final String words;
  final int? maxLines;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(left: context.osml.space(.xxs)),
    child: Text(
      words,
      maxLines: maxLines,
      textAlign: textAlign,
      overflow: maxLines == null ? null : .ellipsis,
      style: context.osml
          .type(.detail)
          .copyWith(color: context.osml.color(.textMuted)),
    ),
  );
}

/// 'Now playing · 1:48 of 4:12' on one line, in smaller letters where the room
/// is too narrow. Its height is the same whatever it says.
class NowPlayingCaption extends StatelessWidget {
  const NowPlayingCaption({super.key, required this.length});

  /// Null while it is unknown.
  final Duration? length;

  static double heightAt(BuildContext context) => 17 * textScaleOf(context);

  @override
  Widget build(BuildContext context) => SizedBox(
    height: heightAt(context),
    child: PaintedApart(
      child: FittedBox(
        fit: .scaleDown,
        alignment: Alignment.topLeft,
        child: _CaptionWords(length: length),
      ),
    ),
  );
}

class _CaptionWords extends ConsumerWidget {
  const _CaptionWords({required this.length});

  final Duration? length;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final position = formatTrackTime(ref.watch(playerPositionProvider));
    final length = this.length;
    final end = length == null || !isSeekableLength(length)
        ? ''
        : ' of ${formatTrackTime(length)}';
    return SpacedCapitals('Now playing · $position$end', ink: .secondInk);
  }
}
