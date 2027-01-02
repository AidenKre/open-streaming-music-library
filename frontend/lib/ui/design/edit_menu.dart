import 'package:flutter/widgets.dart';

import 'field_selection.dart';
import 'ink_marks.dart';
import 'loose_paper.dart';
import 'menu_line.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'pressed_ground.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// A slip of paper with a button for each of [offered], beside each other. In
/// a window too narrow for that they go on in a second row.
class EditMenu extends StatelessWidget {
  const EditMenu({super.key, required this.offered, required this.onEdit});

  final List<FieldEdit> offered;
  final ValueChanged<FieldEdit> onEdit;

  @override
  Widget build(BuildContext context) => LoosePaper(
    lift: const (drop: 3, blur: 8, slip: 5),
    frameInk: context.osml.color(.borderStrong),
    seed: 83,
    child: Wrap(
      children: [
        for (final edit in offered)
          CustomPaint(
            foregroundPainter: edit == offered.first
                ? null
                : _LineBefore(
                    ink: context.osml.color(.borderStrong),
                    seed: edit.index,
                  ),
            child: _EditButton(edit, onTap: () => onEdit(edit)),
          ),
      ],
    ),
  );
}

class _EditButton extends StatelessWidget {
  const _EditButton(this.edit, {required this.onTap});

  final FieldEdit edit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (context, states) => Semantics(
      button: true,
      label: edit.label,
      excludeSemantics: true,
      child: Padding(
        padding: const .symmetric(horizontal: 3),
        child: HotGround(
          isHot: states.contains(WidgetState.hovered),
          child: PressedGround(
            isPressed: states.contains(WidgetState.pressed),
            child: Container(
              constraints: const BoxConstraints(minHeight: 38),
              padding: const .symmetric(horizontal: 9),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: Text(
                  edit.label,
                  style: context.osml
                      .type(.body)
                      .copyWith(
                        color: context.osml.color(.text),
                        fontWeight: FontWeight.w500,
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Types a line down the left edge.
class _LineBefore extends CustomPainter {
  const _LineBefore({required this.ink, required this.seed});

  final Color ink;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) =>
      InkMarks(canvas, weight: FontWeight.w400)
        ..strikeLine(
          const MarkLine('||:|!|', gap: 9, size: 10.5),
          const Offset(0, 9),
          Offset(0, size.height - 9),
          ink: ink,
          seed: seed,
        )
        ..dispose();

  @override
  bool shouldRepaint(_LineBefore old) => ink != old.ink || seed != old.seed;
}
