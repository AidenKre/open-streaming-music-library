import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/painted_apart.dart';
import 'package:frontend/ui/design/cut_paper.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/percent_text.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slider.dart';
import 'package:frontend/ui/design/typed_frame.dart';
import 'package:frontend/ui/design/typed_width.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// How far a key press, minus or plus moves the volume.
const volumeStep = 0.05;

/// The volume in percent, minus, a slider and plus on a strip of paper that
/// fills its place. Dragging the slider paints nothing outside of it again.
class VolumeStrip extends StatelessWidget {
  const VolumeStrip({super.key, required this.onSet});

  /// Called with each new volume, also on the way of a drag. It can be below 0
  /// or above 1 by a [volumeStep].
  final ValueChanged<double> onSet;

  @override
  Widget build(BuildContext context) => PaintedApart(
    child: CustomPaint(
      painter: CutPaperPainter(
        color: context.osml.color(.panelAlt),
        cut: (seed: 69, amplitude: 0.8),
      ),
      foregroundPainter: FramePainter(
        marks: .closed,
        ink: context.osml.color(.firstInk).withValues(alpha: 0.8),
        seed: 70,
      ),
      child: Padding(
        padding: EdgeInsets.only(
          left: context.osml.space(.md),
          bottom: context.osml.space(.xxs),
        ),
        child: _Controls(onSet: onSet),
      ),
    ),
  );
}

class _Controls extends ConsumerWidget {
  const _Controls({required this.onSet});

  final ValueChanged<double> onSet;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final volume = ref.watch(
      playerStateProvider.select((player) => player.volume),
    );
    TextSpan typed(double part) => TextSpan(
      text: percentText(part),
      style: context.osml
          .type(.body)
          .copyWith(color: context.osml.color(.text), fontWeight: .w600),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          // As wide as the longest, so that the slider stays where it is.
          width: typedWidth(context, typed(1)).ceilToDouble(),
          child: Align(
            alignment: Alignment.centerLeft,
            // A screen reader hears it with the slider.
            child: ExcludeSemantics(child: Text.rich(typed(volume))),
          ),
        ),
        SizedBox(
          width: 26,
          child: _StepButton(
            sign: .minus,
            label: 'Volume down',
            onTap: () => onSet(volume - volumeStep),
          ),
        ),
        Expanded(
          child: Slider(
            label: 'Volume',
            value: volume,
            valueInWords: percentText,
            step: volumeStep,
            look: .typed,
            onChanging: onSet,
            onChanged: onSet,
            onCancelled: onSet,
          ),
        ),
        SizedBox(
          width: 34,
          child: _StepButton(
            sign: .add,
            label: 'Volume up',
            onTap: () => onSet(volume + volumeStep),
          ),
        ),
      ],
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.sign,
    required this.label,
    required this.onTap,
  });

  final OsmlSign sign;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (context, states) => Semantics(
      button: true,
      child: PressedGround(
        isPressed: states.contains(WidgetState.pressed),
        child: SizedBox.expand(
          child: Padding(
            padding: EdgeInsets.only(right: context.osml.space(.xs)),
            child: Center(
              child: Sign(sign, label: label, weight: .regular),
            ),
          ),
        ),
      ),
    ),
  );
}
