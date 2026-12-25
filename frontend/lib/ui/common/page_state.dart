import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

import 'page_empty.dart';
import 'page_error.dart';
import 'page_loading.dart';
import 'status_line.dart';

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
/// - [ErrorStatus]: an opaque card with the message as its title, the reason
///   where it is known, 'Try again' where the status can be retried, and the
///   actions. With [PageAction.playOffline] it also says that downloaded music
///   still plays. On a wide layout a printed smudge stands on each side of it.
///
/// The title of the card has one line. One that is too long is cut with '…',
/// and scrolls while the card or a button in it has the focus. The card takes
/// the focus by Tab and by a press on its paper. A screen reader hears the
/// whole title.
///
/// Where `OsmlMotion` does not allow motion, shimmer and glint stand still, and
/// a title that is too long wraps.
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
  Widget build(BuildContext context) => switch (status) {
    ReadyStatus() => SliverMainAxisGroup(slivers: slivers),
    final LoadingStatus status => _RestOfWindow(
      child: PageLoading(status: status, look: loading),
    ),
    final EmptyStatus status => _RestOfWindow(
      child: PageEmpty(status: status, onAction: onAction),
    ),
    final ErrorStatus status => _RestOfWindow(
      child: PageError(
        status: status,
        onAction: onAction,
        onTryAgain: onTryAgain,
      ),
    ),
  };
}

/// [child] as a sliver that is as high as what the slivers before it and the
/// padding at the bottom leave of the window, or as the child where that is
/// higher.
class _RestOfWindow extends StatelessWidget {
  const _RestOfWindow({required this.child});

  final Widget child;

  // A SliverFillRemaining would ask the child for its height before it is laid
  // out, which one with a LayoutBuilder in it cannot tell.
  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) => SliverToBoxAdapter(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: math.max(
            0,
            constraints.viewportMainAxisExtent -
                constraints.precedingScrollExtent -
                MediaQuery.paddingOf(context).bottom,
          ),
        ),
        child: OsmlTextScaleCap(child: child),
      ),
    ),
  );
}

/// The end of a list that is read in parts, as a sliver after its rows.
///
/// A [LoadingStatus] is 'Loading more…'. An [ErrorStatus] is its message, with
/// 'Try again' where it can be retried. The other two take no room.
///
/// The numbers, the reason and the actions of [status] are not shown here.
class ListEnd extends StatelessWidget {
  const ListEnd({super.key, required this.status, required this.onTryAgain});

  /// What is known of the rows after the last one shown.
  final LoadStatus status;

  final VoidCallback onTryAgain;

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(
    child: switch (status) {
      LoadingStatus() => const _InMargins(StatusLine.running('Loading more…')),
      ErrorStatus(:final message, :final canRetry) => _InMargins(
        StatusLine.failed(
          message,
          action: canRetry ? (label: 'Try again', onTap: onTryAgain) : null,
        ),
      ),
      EmptyStatus() || ReadyStatus() => const SizedBox.shrink(),
    },
  );
}

/// The [line] at the end of a list, with the margins of a page.
class _InMargins extends StatelessWidget {
  const _InMargins(this.line);

  final StatusLine line;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final side = layout.responsive<double>(compact: 18, wide: 40);
      return Padding(
        padding: EdgeInsets.fromLTRB(side, 4, side, 0),
        child: line,
      );
    },
  );
}
