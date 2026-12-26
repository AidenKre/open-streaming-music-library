import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'slab.dart';

/// The name of a page or of a part of one, among others: a press goes there,
/// and that of where the user is stands on a slab, turned a little with it.
///
/// It is as wide as its slab, or stands at the left of the width it is given.
class NameLink extends StatelessWidget {
  const NameLink({
    super.key,
    required this.name,
    required this.isMarked,
    this.isQuiet = false,
    required this.onPress,
  });

  final String name;
  final bool isMarked;

  /// Whether a name that is not marked stands back.
  final bool isQuiet;

  final VoidCallback onPress;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return Pressable(
      minHeight: 44,
      onTap: onPress,
      builder: (context, states) => Semantics(
        button: true,
        selected: isMarked,
        label: name,
        excludeSemantics: true,
        child: SizedBox(
          height: 44,
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: 1,
            // The word is in the middle, and the slab reaches further down.
            child: Padding(
              padding: EdgeInsets.only(top: 5 * scale),
              child: _onSlab(
                PressedGround(
                  isPressed: states.contains(WidgetState.pressed),
                  child: Container(
                    height: 27 * scale,
                    padding: const EdgeInsets.fromLTRB(9, 2, 9, 0) * scale,
                    child: _word(context),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _onSlab(Widget word) => !isMarked
      ? word
      : SlabTurn(
          child: Slab(
            ink: .second,
            nearSecondPrint: true,
            seed: 9,
            child: word,
          ),
        );

  Widget _word(BuildContext context) {
    final osml = context.osml;
    final style = osml.type(.title).copyWith(fontSize: 15.03);
    return isMarked
        ? SlabLabel(name, style: style)
        : Text(
            name,
            style: style.copyWith(
              fontWeight: isQuiet ? const FontWeight(320) : FontWeight.w400,
              color: osml.color(isQuiet ? .textMuted : .text),
            ),
          );
  }
}
