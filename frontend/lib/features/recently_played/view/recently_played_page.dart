import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/media_kind.dart';

/// What was played, the newest first: the overview with the first artists,
/// albums, singles and tracks, or everything of one kind.
///
/// Below the title stand the Downloaded chip, Play and Shuffle for all the
/// lists stand for, and the line of the sync while it has something to say.
/// Refresh stands right after the title.
///
/// The overview is titled 'Recently played', on compact with 'Everything you
/// played, newest first' below. Its sections stand under each other on compact;
/// on a wide layout the tracks stand at the left and the others at the right.
/// Each section shows as many as have room, on compact at most five tracks. The
/// words under a cover have one line each. No cover has a play button. A list
/// without rows says so under its heading and has no 'See all >'. Where lists
/// that have rows could not be renewed, one line above the sections says so.
///
/// The page of one kind is titled 'Artists', 'Albums', 'Singles' or 'Tracks',
/// with 'Recently played, newest first' below. Artists, albums and singles
/// stand in a grid of covers, tracks in a list.
///
/// A screen reader hears 'See all artists' for a 'See all >', 'Play recently
/// played' and 'Shuffle recently played' on the overview, and 'Play albums' and
/// 'Shuffle albums' on the page of the albums.
///
/// On a layout that is not compact a hovered item has Play next, + Queue and
/// '...'. An item of a section with covers has no '...' without a pointer.
class RecentlyPlayedPage extends ConsumerWidget {
  const RecentlyPlayedPage({super.key, required this.place});

  final RecentlyPlayedPagePlace place;

  /// The key of the row or cover of the item [id] in the list of [kind]. An
  /// artist and an album can have the same id, and a single is in two lists.
  static Key rowKey(MediaKind kind, String id) =>
      ValueKey('recently_played.${kind.name}.$id');

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
