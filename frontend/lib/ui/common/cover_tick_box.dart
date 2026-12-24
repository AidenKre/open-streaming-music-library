import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/cut_paper.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tick_box.dart';

/// The box on a cover while the user picks: a slab with the tick, or an empty
/// frame, on a ground that tells it from the cover. The card takes its press
/// and speaks for it.
class CoverTickBox extends StatelessWidget {
  const CoverTickBox(
    this.look, {
    super.key,
    required this.label,
    this.seed = 0,
  });

  final TickBoxLook look;

  /// What is picked with it.
  final String label;

  /// Picks the marks of the box, so that neighbours are not drawn alike.
  final int seed;

  /// How wide and high it is where the text has its plain size.
  static const size = 34.0;

  @override
  Widget build(BuildContext context) {
    final sign = Center(
      child: Sign(
        look.sign,
        label: label,
        weight: look.weight,
        ink: look.isTicked ? .textInverse : look.ink,
      ),
    );
    return SizedBox.square(
      dimension: size * textScaleOf(context),
      child: CustomPaint(
        painter: CutPaperPainter(
          color: context.osml.color(.background).withValues(alpha: 0.8),
          cut: (seed: seed, amplitude: 0.6),
        ),
        child: look.isTicked
            ? Slab(ink: .plain, seed: seed, child: sign)
            : Box(
                color: look.canBePicked ? .text : .borderStrong,
                seed: seed,
                child: sign,
              ),
      ),
    );
  }
}
