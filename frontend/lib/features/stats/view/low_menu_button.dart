import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/button_face.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// [button], which opens a menu, in a frame only as high as its label. The
/// frame is level with the top of the buttons beside it, and the place that
/// takes a press is as high as theirs.
class LowMenuButton extends StatelessWidget {
  const LowMenuButton(this.button, {super.key});

  final Button button;

  static const _neighbourHeight = 44.0;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Pressable(
      onTap: button.onTap,
      builder: (_, states) => Semantics(
        button: true,
        label: button.spokenLabel ?? button.label,
        excludeSemantics: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _neighbourHeight),
          child: Column(
            mainAxisSize: .min,
            crossAxisAlignment: .stretch,
            children: [
              Box(
                marks: .broken,
                seed: button.label.length,
                child: PressedGround(
                  isPressed: states.contains(WidgetState.pressed),
                  child: _face,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget get _face => ButtonFace(
    label: button.label,
    showsLabel: true,
    sign: null,
    opensMenu: true,
    isBusy: false,
    isHeavy: false,
    ink: .text,
    lettering: .menu,
  );
}
