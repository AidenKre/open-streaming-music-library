import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';

/// What the shimmer of a page that loads stands for.
enum LoadingShape {
  /// Nothing: there is no shimmer.
  none,

  /// One row of covers, each with the lines for its names, as many as fit the
  /// width.
  covers,

  /// Five rows of a list, three on a wide layout.
  rows,
}

/// How a page looks while it loads.
@immutable
class LoadingLook {
  const LoadingLook({
    this.label = 'Loading…',
    this.shape = LoadingShape.none,
    this.sentence,
  });

  /// What is under way: 'Loading your library…'.
  final String label;

  final LoadingShape shape;

  /// Stands below the shimmer: 'Covers and titles appear as they arrive.'
  final String? sentence;
}

/// The body of a page, as one sliver: the [slivers] of the page itself while
/// its [status] is a [ReadyStatus], else a drawing of that status, which fills
/// what the header leaves of the window. Where that is too little room, the
/// drawing is higher and the page scrolls.
///
/// - [LoadingStatus]: the label of [loading], a progress line and the shimmer.
///   '1,204 of 48,213 tracks' stands there only when both numbers are known;
///   otherwise there is no number, and the line shows unknown progress. A glint
///   crosses the line once in 2 s.
/// - [EmptyStatus]: a crossed-out cover place, the message and the actions.
///   Without a message it is the panel 'No music yet', whose sentence goes with
///   the actions it has. Two printed smudges stand behind it on a wide layout,
///   one on a narrower one.
/// - [ErrorStatus]: an opaque card with the message as its title, 'Try again'
///   where the status can be retried, and the actions. With
///   [PageAction.playOffline] it also says that downloaded music still plays.
///   On a wide layout a printed smudge stands on each side of it.
///
/// The title of the card has one line. One that is too long is cut with '…',
/// and scrolls while the card or a button in it has the focus. The card takes
/// the focus by Tab and by a press on its paper. A screen reader hears the
/// whole title.
///
/// Where `OsmlMotion` does not allow motion, shimmer and glint stand still.
class PageState extends StatelessWidget {
  const PageState({
    super.key,
    required this.status,
    this.loading = const LoadingLook(),
    required this.onAction,
    required this.onTryAgain,
    required this.slivers,
  });

  final LoadStatus status;
  final LoadingLook loading;

  /// Called with the action whose button is pressed.
  final ValueChanged<PageAction> onAction;

  /// Called for 'Try again', which is no [PageAction].
  final VoidCallback onTryAgain;

  /// The content of the page. It is not built under any other status.
  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

/// The end of a list that is read in parts, as a sliver after its rows.
///
/// A [LoadingStatus] is 'Loading more…'. An [ErrorStatus] is its message, with
/// 'Try again' where it can be retried. The other two take no room.
///
/// The numbers and the actions of [status] are not shown here.
class ListEnd extends StatelessWidget {
  const ListEnd({super.key, required this.status, required this.onTryAgain});

  /// What is known of the rows after the last one shown.
  final LoadStatus status;

  final VoidCallback onTryAgain;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
