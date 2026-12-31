import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/player_compact_parts.dart';
import 'package:frontend/features/player/view/player_wide_page.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/ui/common/more_button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/toner_patch.dart';

/// The page of the player: the current track, its transport and the queue. It
/// lies over the page it was opened from, and Close goes back there.
///
/// On a wide layout the cover and the facts stand beside the rest, and only the
/// queue below the transport scrolls. Otherwise all is one column that scrolls
/// as a whole, under Close and the menu button, between which the track stands
/// once its title has left.
///
/// What is not known of the track is left out. While nothing plays the place of
/// the cover is empty, the transport is off and there is no menu.
class PlayerPage extends ConsumerWidget {
  const PlayerPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = ref.watch(
      playerStateProvider.select(
        (player) => (
          track: player.track,
          isLoading: player.loading,
          hint: player.nothingPlayingHint,
        ),
      ),
    );
    final commands = ref.watch(playerCommandsProvider);
    return PageBottomSlot(
      // The page has the controls of the player bar itself.
      slot: const SizedBox.shrink(),
      child: OsmlLayoutBuilder(
        builder: (_, layout) => layout.atLeast(.wide)
            ? PlayerWidePage(
                track: shown.track,
                isLoading: shown.isLoading,
                hint: shown.hint,
              )
            : PageTemplate(_compactSpec(shown, commands)),
      ),
    );
  }

  PageSpec _compactSpec(
    ({PlayerTrack? track, bool isLoading, NothingPlayingHint? hint}) shown,
    PlayerCommands commands,
  ) {
    final (:track, :isLoading, :hint) = shown;
    final menu = [if (track != null) MoreButton(onTap: commands.pressMore)];
    return PageSpec(
      exit: .close,
      tonerPatch: const TonerPatch.overTop(),
      headerButtons: menu,
      showsBell: false,
      firstLineStays: true,
      headerEnd: PlayerCompactHead(track: track, hint: hint),
      slimHead: track == null
          ? null
          : PageSlimHead(
              title: track.title,
              secondLine: track.artist,
              buttons: menu,
            ),
      body: [
        SliverToBoxAdapter(
          child: PlayerCompactControls(track: track, isLoading: isLoading),
        ),
        const QueueSection(placement: .player),
      ],
    );
  }
}
