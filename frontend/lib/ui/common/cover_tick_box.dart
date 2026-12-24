import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/cut_paper.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tick_box.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The box on a cover while the user picks: a slab with a tick, or a frame that
/// is empty or, for what cannot be picked, has a dash in it. It lies on a
/// ground that tells it from the cover. The card takes its press and speaks for
/// it.
class CoverTickBox extends StatelessWidget {
  const CoverTickBox(this.look, {super.key, this.seed = 0});

  final TickBoxLook look;

  /// Picks the marks of the box, so that neighbours are not drawn alike.
  final int seed;

  /// How wide and high it is where the text has its plain size.
  static const _size = 34.0;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: _size * textScaleOf(context),
    child: CustomPaint(
      painter: CutPaperPainter(
        color: context.osml.color(.background).withValues(alpha: 0.8),
        cut: (seed: seed, amplitude: 0.6),
      ),
      child: _box(context.osml),
    ),
  );

  Widget _box(OsmlTokens osml) {
    final markStyle = osml.type(.body).copyWith(fontSize: 20);
    return switch (look) {
      .ticked => Slab(
        ink: .plain,
        seed: seed,
        child: Center(
          child: SlabLabel(
            OsmlSign.boxTick,
            style: markStyle.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
      ),
      .empty => Box(color: .text, seed: seed, child: const SizedBox.expand()),
      .unpickable => Box(
        color: .borderStrong,
        seed: seed,
        child: Center(
          child: Text(
            OsmlSign.minus.characters,
            style: markStyle.copyWith(color: osml.color(.textMuted)),
          ),
        ),
      ),
    };
  }
}
