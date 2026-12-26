import 'package:flutter/widgets.dart';
import 'package:frontend/features/album/view/album_facts_line.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/sign.dart';

/// The lines of facts of an album with '(i)' at their right end. A press
/// anywhere on them opens Get info.
class AlbumInfoButton extends StatelessWidget {
  const AlbumInfoButton({
    super.key,
    required this.lines,
    required this.below,
    required this.onTap,
    this.roomAtRight = 0,
  });

  /// The facts, a line each; an empty one is left out.
  final List<List<String>> lines;

  /// What ends the lines, inside the button.
  final Widget below;

  final VoidCallback onTap;

  /// How far '(i)' stands from the right edge of the lines.
  final double roomAtRight;

  static const _above = 10.0;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    minHeight: 0,
    ringOutside: 4,
    builder: (context, states) => PressedGround(
      isPressed: states.contains(WidgetState.pressed),
      child: Semantics(
        button: true,
        label: 'Get info',
        value: [for (final facts in lines) ...facts].join(' · '),
        excludeSemantics: true,
        child: Padding(
          padding: EdgeInsets.only(top: _above, right: roomAtRight),
          child: Row(
            crossAxisAlignment: .start,
            spacing: 8,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: .stretch,
                  spacing: 4,
                  children: [
                    for (final facts in lines)
                      if (facts.isNotEmpty) AlbumFactsLine(facts),
                    below,
                  ],
                ),
              ),
              const Sign(.info, label: 'Get info', ink: .firstInk),
            ],
          ),
        ),
      ),
    ),
  );
}
