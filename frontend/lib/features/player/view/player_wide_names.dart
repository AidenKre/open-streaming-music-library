import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/now_playing_texts.dart';
import 'package:frontend/features/player/view/player_marquees.dart';
import 'package:frontend/ui/common/more_button.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/marquee.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The title and the artist, with the source of the track and the button of its
/// menu over the empty room above the letters of the title.
class PlayerWideNames extends ConsumerWidget {
  const PlayerWideNames(this.track, this.hint, {super.key});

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
                PlayerTitle(track.title, step: .displayPlayer),
              if (track?.artist case final artist?)
                PulledUp(by: _aroundArtist * textScale, child: _Artist(artist)),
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

/// The artist on one line, which scrolls where it is too long.
class _Artist extends StatelessWidget {
  const _Artist(this.name);

  final String name;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return Padding(
      padding: EdgeInsets.only(left: osml.space(.xxs)),
      child: Marquee(
        lines: [
          MarqueeLine(
            name,
            step: .title,
            style: osml
                .type(.title)
                .copyWith(
                  color: osml.color(.text),
                  fontWeight: const FontWeight(520),
                ),
          ),
        ],
      ),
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
