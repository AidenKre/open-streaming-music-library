import 'package:flutter/widgets.dart';

import 'loose_paper.dart';
import 'osml_theme.dart';
import 'paper_grain.dart';
import 'scrolling_content.dart';

/// The paper of a menu, or of a list that opens like one: with a typed frame, a
/// [PaperGrain], a soft shadow, and a hatched print in the first ink that shows
/// 6 pixels past its right and its bottom edge.
///
/// It is as high as [child] and [padding]. Where it has less room, they scroll.
class MenuPaper extends StatelessWidget {
  const MenuPaper({
    super.key,
    required this.seed,
    required this.padding,
    required this.child,
  });

  /// Picks how the paper is cut and the marks of its frame.
  final int seed;

  /// From the edges of the paper to [child], 4 pixels or more above and below.
  final EdgeInsets padding;

  final Widget child;

  /// How far the marks of the frame reach into the paper. What scrolls goes out
  /// of sight there.
  static const _marksRoom = EdgeInsets.symmetric(vertical: 4);

  @override
  Widget build(BuildContext context) => LoosePaper(
    lift: const (drop: 6, blur: 16, slip: 6),
    frameInk: context.osml.color(.borderStrong),
    seed: seed,
    child: PaperGrain(
      child: Padding(
        padding: _marksRoom,
        child: ScrollingContent(padding: padding - _marksRoom, child: child),
      ),
    ),
  );
}
