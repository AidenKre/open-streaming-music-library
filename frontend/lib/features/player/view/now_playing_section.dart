import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/now_playing_compact.dart';
import 'package:frontend/features/player/view/now_playing_wide.dart';
import 'package:frontend/features/player/view/player_track_press.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// What plays, for Home: the cover on plates that move, the title, the artist,
/// the album, where the music comes from, the position, Pause or Play, and Open
/// player. On a wide layout also the next track, Go to album and Go to artist.
///
/// It is as wide as its room and as high as it needs, and brings no margins:
/// the plates reach up to 30 pixels past it. A tap that no button takes opens
/// the player.
///
/// What is not known is left out. Where the music comes from and the next track
/// keep their room, so that nothing moves when they come. While nothing plays
/// the place of the cover is empty, and beside it stands the hint, if there is
/// one, and nothing to press.
class NowPlayingSection extends ConsumerWidget {
  const NowPlayingSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(playerStateProvider);
    return OsmlTextScaleCap(
      child: OsmlLayoutBuilder(
        builder: (context, layout) {
          final isWide = layout.atLeast(.wide);
          final track = state.track;
          if (track == null) {
            return isWide
                ? NothingPlayingWide(state.nothingPlayingHint)
                : NothingPlayingCompact(state.nothingPlayingHint);
          }
          return PlayerTrackPress(
            onOpenPlayer: ref.watch(playerCommandsProvider).pressNowPlaying,
            ringOutside: 6,
            child: isWide
                ? NowPlayingWide(state, track)
                : NowPlayingCompact(state, track),
          );
        },
      ),
    );
  }
}
