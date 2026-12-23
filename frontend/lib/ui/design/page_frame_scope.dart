import 'package:flutter/widgets.dart';

/// What the frame of the app offers the page below it. Every part is optional.
/// A scope inside another adds to it: a part that it leaves null is that of
/// the next scope above.
class PageFrameScope extends StatelessWidget {
  const PageFrameScope({
    super.key,
    this.place,
    this.startOffset,
    this.onOffset,
    this.toTopCount,
    this.bell,
    required this.child,
  });

  final BottomSlotPlace? place;

  /// The scroll offset at which the page starts.
  final double? startOffset;

  /// Is told the page's scroll offset; see [reportOffset].
  final ValueChanged<double>? onOffset;

  /// The page goes to its top each time this rises.
  final int? toTopCount;

  /// The frame's bell, for the first line of the page.
  final Widget? bell;

  final Widget child;

  /// The place for the page's bottom slot, or null when the frame has none.
  /// [context] rebuilds when it is another place, not when its content changes.
  static BottomSlotPlace? placeOf(BuildContext context) =>
      throw UnimplementedError();

  /// The [startOffset], or null; [context] rebuilds when it changes.
  static double? startOffsetOf(BuildContext context) =>
      throw UnimplementedError();

  /// The [toTopCount], or null; [context] rebuilds when it changes.
  static int? toTopCountOf(BuildContext context) => throw UnimplementedError();

  /// The [bell], or null; [context] rebuilds when it changes.
  static Widget? bellOf(BuildContext context) => throw UnimplementedError();

  /// Tells [offset] to the [onOffset] there is now, if any. [context] does not
  /// rebuild when that changes.
  static void reportOffset(BuildContext context, double offset) =>
      throw UnimplementedError();

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

/// Where the frame shows the bottom slot of a page. The frame keeps one, gives
/// it to its [PageFrameScope] and shows it with a [BottomSlotView].
///
/// It holds one widget at a time: that of the last page that gave one and,
/// when that page takes it back or goes, that of the one before.
class BottomSlotPlace {}

/// Shows what [place] holds, or [empty]. A change is shown in the frame in
/// which the page makes it.
class BottomSlotView extends StatefulWidget {
  const BottomSlotView({
    super.key,
    required this.place,
    this.empty = const SizedBox.shrink(),
  });

  final BottomSlotPlace place;
  final Widget empty;

  @override
  State<BottomSlotView> createState() => _BottomSlotViewState();
}

class _BottomSlotViewState extends State<BottomSlotView> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

/// Shows [child], and holds [slot] in the [PageFrameScope.place] above for as
/// long as this is in the tree. Without a place [slot] is not shown.
///
/// [slot] is built below the [BottomSlotView]: it finds the inherited widgets
/// of the frame, not those of the page. A new [slot] takes the turn of the one
/// before; one given after null comes last.
class PageBottomSlot extends StatefulWidget {
  const PageBottomSlot({super.key, required this.slot, required this.child});

  final Widget? slot;
  final Widget child;

  @override
  State<PageBottomSlot> createState() => _PageBottomSlotState();
}

class _PageBottomSlotState extends State<PageBottomSlot> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
