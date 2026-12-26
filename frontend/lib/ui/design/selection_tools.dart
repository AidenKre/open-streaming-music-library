import 'package:flutter/widgets.dart';

import 'cut_paper.dart';
import 'edit_menu.dart';
import 'field_selection.dart';
import 'inside_window.dart';
import 'osml_theme.dart';
import 'text_scale_cap.dart';
import 'window_margins.dart';

// The measures here are from the approved drawing: see tokens.dart.

const _handleSize = Size(12, 15);

/// The handles at both ends of [selection] and its edit menu, over the whole
/// window. Each is there while what it belongs to is in [sight].
class SelectionTools extends StatelessWidget {
  const SelectionTools(this.selection, {super.key, required this.sight});

  final FieldSelection selection;

  /// The part of the window that the field can be seen in.
  final Rect sight;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: selection.surroundings,
    builder: (context, _) {
      final offered = selection.offered;
      final handle = _handleSize * textScaleOf(context);
      return Stack(
        children: [
          if (selection.hasHandles)
            for (final end in SelectionEnd.values)
              if (selection.footOf(end) case final foot?
                  when sight.inflate(1).contains(foot))
                _Handle(
                  key: ValueKey(end),
                  selection,
                  end,
                  foot: foot,
                  size: handle,
                ),
          if (selection.isMenuOpen &&
              offered.isNotEmpty &&
              sight.overlaps(selection.selectedArea))
            Positioned.fill(
              child: CustomSingleChildLayout(
                delegate: _placeOfMenu(context, handle),
                child: EditMenu(offered: offered, onEdit: selection.apply),
              ),
            ),
        ],
      );
    },
  );

  SingleChildLayoutDelegate _placeOfMenu(BuildContext context, Size handle) {
    final margins =
        windowMargins(MediaQuery.of(context)) + const EdgeInsets.all(8);
    return switch (selection.pointer) {
      final pointer? => _AtPointer(pointer, margins: margins),
      null => _AtSelection(
        selection.selectedArea.intersect(sight),
        margins: margins,
        belowIt: selection.hasHandles ? handle.height : 0,
      ),
    };
  }
}

/// A piece of cut paper that hangs from the lower corner of a letter, outside
/// of what is selected, and moves [end] of [selection] as it is dragged.
class _Handle extends StatefulWidget {
  const _Handle(
    this.selection,
    this.end, {
    super.key,
    required this.foot,
    required this.size,
  });

  final FieldSelection selection;
  final SelectionEnd end;

  /// The corner it hangs from.
  final Offset foot;
  final Size size;

  @override
  State<_Handle> createState() => _HandleState();
}

class _HandleState extends State<_Handle> {
  /// How far it can be missed, but upwards, where the text is.
  static const _around = 14.0;

  /// From the finger to the line that it moves the end on.
  Offset _toLine = Offset.zero;

  @override
  Widget build(BuildContext context) {
    final _Handle(:selection, :end, :foot, :size) = widget;
    final left = switch (end) {
      .first => foot.dx - size.width,
      .last => foot.dx,
    };
    return Positioned(
      left: left - _around,
      top: foot.dy,
      child: GestureDetector(
        behavior: .opaque,
        excludeFromSemantics: true,
        dragStartBehavior: .down,
        onPanStart: (drag) => _toLine =
            foot - Offset(0, selection.lineHeight / 2) - drag.globalPosition,
        onPanUpdate: (drag) =>
            selection.moveEnd(end, drag.globalPosition + _toLine),
        onPanEnd: (_) => selection.openMenu(),
        child: Padding(
          padding: const .fromLTRB(_around, 0, _around, 2 * _around),
          child: CustomPaint(
            size: size,
            painter: CutPaperPainter(
              color: context.osml.color(.firstInk),
              cut: (seed: 5 + end.index, amplitude: 0.8),
            ),
          ),
        ),
      ),
    );
  }
}

/// Above the middle of [selected], or below it where there is no room above.
class _AtSelection extends InsideWindow {
  const _AtSelection(
    this.selected, {
    required super.margins,
    required this.belowIt,
  });

  final Rect selected;

  /// The height of what hangs from [selected].
  final double belowIt;

  static const _toSelection = 10.0;

  @override
  Offset wantedIn(Rect room, Size size) {
    final above = selected.top - _toSelection - size.height;
    return Offset(
      selected.center.dx - size.width / 2,
      above >= room.top ? above : selected.bottom + belowIt + _toSelection,
    );
  }

  @override
  bool shouldRelayout(_AtSelection old) =>
      selected != old.selected ||
      belowIt != old.belowIt ||
      margins != old.margins;
}

/// Below and right of [pointer], or above it where there is no room below.
class _AtPointer extends InsideWindow {
  const _AtPointer(this.pointer, {required super.margins});

  final Offset pointer;

  static const _toPointer = 2.0;

  @override
  Offset wantedIn(Rect room, Size size) {
    final below = pointer.dy + _toPointer;
    return Offset(
      pointer.dx + _toPointer,
      below + size.height <= room.bottom
          ? below
          : pointer.dy - _toPointer - size.height,
    );
  }

  @override
  bool shouldRelayout(_AtPointer old) =>
      pointer != old.pointer || margins != old.margins;
}
