import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
