import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/library_scope.dart';

/// The page of [album]: its cover, facts and buttons, and its tracks. While
/// there is nothing of it to show, only Back stands above what the state says:
/// that it loads, that it could not be read, with 'Try again', or that it has
/// left the library.
///
/// On a wide layout the cover, two lines of facts and 'Go to artist' stand in a
/// column at the left, which stays while the rest scrolls. At the right are
/// 'Library · Album' with the name of the tab, the title and the artist, then
/// the buttons, of which Play, Shuffle, 'Play next', '+ Queue' and '...' wrap
/// together where they do not fit on one line. On any narrower layout all of it
/// is one column, with one line of facts, and 'Play next', '+ Queue' and 'Go to
/// artist' are only in the menu of '...'. There the slim head takes over once
/// the line 'Tracks · 11' has come up to it.
///
/// - Play, Shuffle, 'Play next' and '+ Queue' are off while the state cannot
///   play, and the reason stands below them where the state has one. A screen
///   reader calls the first two 'Play album' and 'Shuffle album', and '...'
///   'More actions'.
/// - 'Download album' is there only while the state offers it. '4 of 11 on this
///   device' is there with and without it.
/// - Refresh stands left of Select, also in the slim head, and is off while the
///   state cannot refresh.
/// - While the state is busy, no button that plays, queues or downloads takes a
///   press, and each shows it.
///
/// What the sync says stands above the tracks. A track has the marks of its
/// row, and Download only where its row offers it. 'Play next' and '+ Queue'
/// come to a wide row that is hovered or has the focus, where the track can
/// play. More tracks are asked for before the last one is reached, and what the
/// state says of them stands after it.
///
/// A fact, a number, a length or an artist that is not known is left out.
class AlbumPage extends ConsumerWidget {
  const AlbumPage({super.key, required this.album});

  final AlbumScope album;

  /// The key of the row of the track [id].
  static Key rowKey(String id) => throw UnimplementedError();

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
