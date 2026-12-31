import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'button_lines.dart';
import 'ink_marks.dart';
import 'layout.dart';
import 'osml_theme.dart';
import 'panel_paper.dart';
import 'panel_route.dart';
import 'scrolling_content.dart';
import 'tape.dart';
import 'torn_sheet.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// How wide a centred [Sheet] is where the window is wider than a phone, from
/// the narrowest. In a window with less room it is as wide as that allows.
enum SheetWidth {
  narrow(440),

  /// For a question with a few lines to read.
  medium(550),

  /// For rows with buttons.
  wide(740);

  const SheetWidth(this._pixels);

  final double _pixels;
}

/// A torn sheet of paper with tape at its upper corners, in a [PanelRoute],
/// which says by its [PanelRoute.place] where the sheet stands; outside of one
/// it is centred:
///
/// - centred, on a phone with 10 pixels of page at each side, otherwise as wide
///   as [width];
/// - from the bottom, with 6 pixels of page at each side. It is torn along the
///   top only, has one strip of tape, and a grip in the middle of its top.
///
/// It is as high as its content, and at most 90% of the room it is given. Then
/// what is above [buttons] scrolls.
class Sheet extends StatelessWidget {
  const Sheet({
    super.key,
    required this.name,
    this.showsName = true,
    this.width = SheetWidth.narrow,
    required this.child,
    this.buttons = const [],
    this.aboveButtons = 0,
  }) : _isSliver = false;

  /// With a [sliver] as its content, for a list that can be long: only the rows
  /// in view are built.
  const Sheet.sliver({
    super.key,
    required this.name,
    this.showsName = true,
    this.width = SheetWidth.narrow,
    required Widget sliver,
    this.buttons = const [],
    this.aboveButtons = 0,
  }) : child = sliver,
       _isSliver = true;

  /// What a screen reader says when the sheet opens.
  final String name;

  /// Whether [name] is also printed at the head of a centred sheet, where it
  /// scrolls with [child]. A sheet from the bottom never prints it.
  final bool showsName;

  /// Has no effect on a phone or on a sheet from the bottom.
  final SheetWidth width;

  /// The content, as high as it likes. In a centred sheet it stands inside the
  /// margins of the paper; from the bottom it has the whole width of it and
  /// begins below the grip, 30 pixels from the top edge.
  final Widget child;
  final bool _isSliver;

  /// They stay in view at the foot of the sheet, the main one last. Those that
  /// fit stand side by side: on a phone they share the width, otherwise they
  /// stand at the right. If they do not fit, each has a line of its own, the
  /// main one on top.
  final List<Widget> buttons;

  /// Between what scrolls and the [buttons]. It stays free when the sheet has
  /// no room for all of its content.
  final double aboveButtons;

  @override
  Widget build(BuildContext context) {
    final place = _placeOf(context);
    return PanelBox(
      name: name,
      sizeIn: (layout, room) => Size(switch (place) {
        .bottom => room.width - 2 * 6,
        .centred => _centredWidth(room.width - 2 * 10, layout),
      }, room.height * 0.9),
      builder: (layout) => switch (place) {
        .bottom => _paperFromBottom(layout),
        .centred => PanelPaper(
          margins: _marginsIn(layout),
          name: showsName ? name : null,
          foot: buttons.isEmpty
              ? null
              : Padding(
                  padding: EdgeInsets.only(top: aboveButtons),
                  child: _buttonLines(layout),
                ),
          isSliver: _isSliver,
          child: child,
        ),
      },
    );
  }

  static PanelPlace _placeOf(BuildContext context) =>
      switch (ModalRoute.of(context)) {
        PanelRoute(:final place) => place,
        _ => .centred,
      };

  double _centredWidth(double most, OsmlLayout layout) =>
      layout.atLeast(.medium) ? math.min(width._pixels, most) : most;

  PaperMargins _marginsIn(OsmlLayout layout) => layout.atLeast(.medium)
      ? switch (width) {
          .narrow => const PaperMargins.narrow(belowName: 24),
          .medium || .wide => const PaperMargins(
            side: 40,
            besideFoot: 36,
            top: 32,
            bottom: 40,
            belowName: 28,
          ),
        }
      : const PaperMargins(side: 18, top: 20, bottom: 20, belowName: 18);

  Widget _paperFromBottom(OsmlLayout layout) => Tape.onBottomMenu(
    child: TornSheet.fromBottom(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _Grip(),
          Flexible(
            child: _isSliver
                ? ScrollingContent.slivers(slivers: [child])
                : ScrollingContent(child: child),
          ),
          if (buttons.isNotEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(18, aboveButtons, 18, 20),
              child: _buttonLines(layout),
            ),
        ],
      ),
    ),
  );

  Widget _buttonLines(OsmlLayout layout) => ButtonLines(
    shareWidth: !layout.atLeast(.medium),
    spacing: layout.responsive(compact: 10, medium: 14),
    children: buttons,
  );
}

/// The typed handle at the top of a sheet from the bottom.
class _Grip extends StatelessWidget {
  const _Grip();

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(double.infinity, 30),
    painter: _GripPainter(context.osml.color(.borderStrong)),
  );
}

class _GripPainter extends CustomPainter {
  const _GripPainter(this.ink);

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final middle = Offset(size.width / 2, 14);
    InkMarks(canvas, weight: FontWeight.w800)
      ..strikeLine(
        const MarkLine('=', gap: 7, size: 12),
        middle - const Offset(22, 0),
        middle + const Offset(22, 0),
        ink: ink,
        seed: 0,
      )
      ..dispose();
  }

  @override
  bool shouldRepaint(_GripPainter old) => ink != old.ink;
}
