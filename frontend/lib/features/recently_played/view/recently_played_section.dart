import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';

/// 'Recently played' on a page of another feature: the heading with 'See all >'
/// and one line of the albums played last, as many as have room.
///
/// It is as wide as the room it is given and has no margins. A cover has no
/// play button; a press on it opens the album. On a layout that is not compact
/// a hovered album has Play next, + Queue and '...'.
///
/// On a wide layout a cover is 118 pixels wide and the next one begins 164
/// pixels after it, under a search 100 and 144 pixels. On a narrower one the
/// covers fill the room: two, or as many more as leave each 150 pixels.
///
/// While there is no album, a line under the heading says that they load, that
/// there are none, or that they could not be read, there with 'Try again'.
/// 'See all >' is only there with albums.
///
/// The page around it hands over its Downloaded filter with
/// `RecentlyPlayedCommands.setDownloadedOnly`, and shows the line of the sync.
/// The key of a cover is that of `RecentlyPlayedPage.rowKey`.
class RecentlyPlayedSection extends ConsumerWidget {
  const RecentlyPlayedSection({super.key, required this.place});

  final RecentlyPlayedSectionPlace place;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
