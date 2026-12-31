import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/now_playing_parts.dart';
import 'package:frontend/features/player/view/now_playing_texts.dart';
import 'package:frontend/features/player/view/player_times_and_slider.dart';
import 'package:frontend/features/player/view/player_transport.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/ui/common/crossed_cover_place.dart';
import 'package:frontend/ui/common/facts_line.dart';
import 'package:frontend/ui/common/more_button.dart';
import 'package:frontend/ui/design/cut_line.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/scrollbar.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/toner_patch.dart';

/// The cover of the [track], [size] pixels wide and high, and under it what is
/// known of the track and its album, with the ways to both.
class PlayerCoverColumn extends StatelessWidget {
  const PlayerCoverColumn(this.track, {super.key, required this.size});

  final PlayerTrack? track;
  final double size;

  static const _aboveCover = 72.0;

  /// The plates reach into it.
  static const _belowCover = 64.0;

  static const _patchBeside = 32.0;
  static const _patchHeight = 80.0;
  static const _patchBelowPage = 30.0;

  @override
  Widget build(BuildContext context) {
    final track = this.track;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        const Positioned(
          left: -_patchBeside,
          right: -_patchBeside + 4,
          bottom: -_patchBelowPage,
          height: _patchHeight,
          child: TonerPatch(slide: Size(14, 4)),
        ),
        Column(
          crossAxisAlignment: .stretch,
          children: [
            const SizedBox(height: _aboveCover),
            SizedBox.square(
              dimension: size,
              child: track == null
                  ? CrossedCoverPlace(size: size)
                  : NowPlayingCover(
                      track.coverArtId,
                      platesSeed: 23,
                      platesReach: 1.1,
                    ),
            ),
            const SizedBox(height: _belowCover),
            if (track != null)
              Padding(
                padding: EdgeInsets.only(left: context.osml.space(.xxs)),
                child: _Facts(track),
              ),
          ],
        ),
      ],
    );
  }
}

class _Facts extends ConsumerWidget {
  const _Facts(this.track);

  final PlayerTrack track;

  static const _aboveLine = 5.4;
  static const _belowLine = 9.6;
  static const _aboveButtons = 10.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final facts = ref.watch(playerFactsProvider);
    final osml = context.osml;
    final muted = osml.type(.body).copyWith(color: osml.color(.textMuted));
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        // Without words the line keeps its height.
        Row(
          spacing: osml.space(.sm),
          children: [
            Expanded(
              child: Text(
                facts.format ?? '',
                maxLines: 1,
                overflow: .ellipsis,
                style: muted,
              ),
            ),
            if (facts.place case final place?) Text(place, style: muted),
          ],
        ),
        const SizedBox(height: _aboveLine),
        const CutLine(),
        const SizedBox(height: _belowLine),
        if (track.album case final album? when namesAlbum(album))
          Text(
            album,
            maxLines: 1,
            overflow: .ellipsis,
            style: osml
                .type(.title)
                .copyWith(color: osml.color(.text), fontWeight: .w600),
          ),
        FactsLine(facts.album),
        const SizedBox(height: _aboveButtons),
        NowPlayingGoTo(track, spacing: 14),
      ],
    );
  }
}

/// Where the music comes from, the title and the artist of the [track] with its
/// transport, and in the rest of the height the queue, which scrolls by itself.
class PlayerControlsColumn extends StatelessWidget {
  const PlayerControlsColumn({
    super.key,
    required this.track,
    required this.isLoading,
    required this.hint,
  });

  final PlayerTrack? track;
  final bool isLoading;
  final NothingPlayingHint? hint;

  static const _top = 28.0;

  /// The queue reaches this much further at both sides, for the ground of its
  /// rows and its scrollbar.
  static const _besideLeft = 8.0;
  static const _besideRight = 16.0;

  static const _aboveTimes = 20.0;
  static const _aboveButtons = 16.0;
  static const _aboveRule = 9.0;
  static const _belowRule = 11.0;

  @override
  Widget build(BuildContext context) {
    final track = this.track;
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        const SizedBox(height: _top),
        Padding(
          padding: const EdgeInsets.only(
            left: _besideLeft,
            right: _besideRight,
          ),
          child: Column(
            crossAxisAlignment: .stretch,
            children: [
              _Names(track, hint),
              const SizedBox(height: _aboveTimes),
              PlayerTimesAndSlider(
                track: track,
                isLoading: isLoading,
                isWide: true,
              ),
              const SizedBox(height: _aboveButtons),
              const PlayerTransport(isWide: true),
              if (track?.unsupportedCodec case final sentence?)
                PlayerCodecSentence(sentence),
              const SizedBox(height: _aboveRule),
              const Rule(color: .borderStrong, seed: 3),
              const SizedBox(height: _belowRule),
            ],
          ),
        ),
        const Expanded(child: _Queue()),
      ],
    );
  }
}

/// The title and the artist, with the source of the track and the button of its
/// menu over the empty room above the letters of the title.
class _Names extends ConsumerWidget {
  const _Names(this.track, this.hint);

  final PlayerTrack? track;
  final NothingPlayingHint? hint;

  static const _titleTop = 27.0;
  static const _aroundArtist = 4.5;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = this.track;
    final textScale = textScaleOf(context);
    return Stack(
      children: [
        Padding(
          padding: EdgeInsets.only(top: _titleTop * textScale),
          child: Column(
            crossAxisAlignment: .stretch,
            children: [
              if (track == null)
                const Display(nothingPlayingTitle, step: .displayPlayer)
              else
                NowPlayingTitle(track.title, step: .displayPlayer),
              if (track?.artist case final artist?)
                PulledUp(
                  by: _aroundArtist * textScale,
                  child: NowPlayingArtist(artist, step: .title),
                ),
              if (hint case final hint?) NowPlayingHint(hint),
            ],
          ),
        ),
        if (track != null)
          Row(
            children: [
              const Expanded(child: _Source()),
              MoreButton(onTap: ref.watch(playerCommandsProvider).pressMore),
            ],
          ),
      ],
    );
  }
}

class _Source extends ConsumerWidget {
  const _Source();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: EdgeInsets.only(
      left: context.osml.space(.xxs),
      right: context.osml.space(.sm),
    ),
    child: DefaultTextStyle.merge(
      maxLines: 1,
      overflow: .ellipsis,
      child: SpacedCapitals(
        ref.watch(playerStateProvider.select(nowPlayingFrom)),
        ink: .secondInk,
      ),
    ),
  );
}

/// The queue in a scroll view of its own.
class _Queue extends StatefulWidget {
  const _Queue();

  @override
  State<_Queue> createState() => _QueueState();
}

class _QueueState extends State<_Queue> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OsmlScrollbar(
    controller: _scroll,
    shownAtFirst: PageFrameScope.showsScrollbarOf(context),
    child: CustomScrollView(
      controller: _scroll,
      slivers: const [QueueSection(placement: .player)],
    ),
  );
}
