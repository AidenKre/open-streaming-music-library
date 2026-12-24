import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The player above the tabs of a frame below the wide class: 56 pixels high at
/// a text scale of 1 and higher with larger text, and as wide as its room.
///
/// While a track plays or is paused it has, from the left, the cover, the title
/// over the artist, and the buttons Previous track, Play or Pause, and Next
/// track. In a room of 480 pixels or more Shuffle stands before them and Repeat
/// after them. A line along the top edge shows how far the track is; it looks
/// unknown while the length is not known.
///
/// While nothing plays it says so in the line of the title, with the short
/// words of the hint below if there is one. The place of the cover and the line
/// are empty, and nothing can be pressed.
///
/// An artist that is not known is left out. A title or an artist too long for
/// its room scrolls, both on one timeline.
///
/// A screen reader finds the line as 'Position'; an empty one it skips. Repeat
/// is called 'Repeat all' and 'Repeat one' while it does that.
class MiniPlayerSection extends ConsumerWidget {
  const MiniPlayerSection({super.key, required this.onOpenPlayer});

  /// Called for a tap on the cover, the names or the free room up to the
  /// buttons.
  final VoidCallback onOpenPlayer;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
