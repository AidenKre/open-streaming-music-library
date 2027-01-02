import 'package:flutter/widgets.dart';

import 'button.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'sign.dart';
import 'text_scale_cap.dart';
import 'tick_box.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Narrows a list to one kind of thing: a tick box and its name,
/// '[ ] Downloaded', pressed as a whole.
///
/// It shows what [isChosen] says, and a press only reports. It is 44 pixels
/// high and as wide as its text with 6 pixels at each side; in more room it
/// begins at the left. It is drawn pressed as a `Button` is. A disabled one is
/// in [OsmlColor.textDisabled] and still shows its tick.
///
/// A screen reader finds a checkbox named [label] and [count], ticked or not.
class Chip extends StatelessWidget {
  const Chip({
    super.key,
    required this.label,
    required this.isChosen,
    this.count,
    this.enabled = true,
    required this.onTap,
  }) : assert(label != '', 'A chip needs a label.');

  final String label;
  final bool isChosen;

  /// How many things there are of this kind, after the label: 'Waiting 1'.
  /// Null when it is not known, and then left out.
  final int? count;

  /// Whether it can be pressed. One that cannot takes no press and no focus.
  final bool enabled;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final words = [label, ?count].join(' ');
    return OsmlTextScaleCap(
      child: Pressable(
        enabled: enabled,
        onTap: onTap,
        builder: (context, states) => Semantics(
          label: words,
          checked: isChosen,
          excludeSemantics: true,
          child: PressedGround(
            isPressed: states.contains(WidgetState.pressed),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: Button.leastSize.height),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: _boxAndWords(context.osml, words),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _boxAndWords(OsmlTokens osml, String words) {
    final look = isChosen ? TickBoxLook.ticked : TickBoxLook.empty;
    final OsmlColor wordInk = isChosen ? .text : .textMuted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: osml.space(.sm),
      children: [
        Sign(
          look.sign,
          label: label,
          weight: look.weight,
          ink: enabled ? look.ink : .textDisabled,
        ),
        Flexible(
          child: Text(
            words,
            style: osml
                .type(.body)
                .copyWith(
                  fontWeight: isChosen ? FontWeight.w600 : FontWeight.w400,
                  color: osml.color(enabled ? wordInk : .textDisabled),
                ),
          ),
        ),
      ],
    );
  }
}
