import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'display.dart';
import 'layout.dart';
import 'scrolling_content.dart';
import 'tape.dart';
import 'tokens.dart';
import 'torn_sheet.dart';

/// The room of a panel, and what a screen reader says when it opens: its
/// [name].
class PanelBox extends StatelessWidget {
  const PanelBox({
    super.key,
    required this.name,
    required this.sizeIn,
    required this.builder,
  });

  final String name;

  /// How wide the panel is and how high it may be in the room it is given. A
  /// width below zero, as in a window without a size, counts as none.
  final Size Function(OsmlLayout layout, Size room) sizeIn;

  final Widget Function(OsmlLayout layout) builder;

  @override
  Widget build(BuildContext context) => Semantics(
    scopesRoute: true,
    namesRoute: true,
    explicitChildNodes: true,
    label: name,
    child: OsmlLayoutBuilder(
      builder: (context, layout) => LayoutBuilder(
        builder: (context, room) {
          final size = sizeIn(layout, room.biggest);
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: size.height),
            child: SizedBox(
              width: math.max(0, size.width),
              child: builder(layout),
            ),
          );
        },
      ),
    ),
  );
}

/// Where the content of a [PanelPaper] stands on it, and how its name is
/// printed.
class PaperMargins {
  const PaperMargins({
    required this.side,
    double? besideFoot,
    required this.top,
    required this.bottom,
    required this.belowName,
    this.nameStep = OsmlType.displaySmall,
    this.nameAlign = TextAlign.start,
  }) : besideFoot = besideFoot ?? side;

  /// For a paper of 440 pixels on a window wider than a phone.
  const PaperMargins.narrow({required this.belowName})
    : side = 36,
      besideFoot = 36,
      top = 15,
      bottom = 22,
      nameStep = OsmlType.display,
      nameAlign = TextAlign.center;

  final double side;
  final double besideFoot;

  /// Below the [TornSheet.edgeRoom], or the [TornSheet.linedEdgeRoom] of a
  /// double lined paper.
  final double top;
  final double bottom;
  final double belowName;
  final OsmlType nameStep;
  final TextAlign nameAlign;
}

/// A torn sheet of paper with tape at its upper corners, as high as what is on
/// it. Where there is less room, what is above [foot] scrolls.
class PanelPaper extends StatelessWidget {
  const PanelPaper({
    super.key,
    required this.margins,
    required this.name,
    required this.child,
    this.isSliver = false,
    this.isDoubleLined = false,
    required this.foot,
  });

  final PaperMargins margins;

  /// Printed at the head, where it scrolls with [child]; null for none.
  final String? name;
  final Widget child;

  /// Whether [child] is a sliver.
  final bool isSliver;

  /// Whether the paper is a [TornSheet.doubleLined]. What scrolls then stays
  /// inside its lines.
  final bool isDoubleLined;

  /// What stays in view below [child]; null for nothing.
  final Widget? foot;

  /// How far inside the sides of a [TornSheet.doubleLined] its inner line ends.
  static const _insideLines = 13.0;

  @override
  Widget build(BuildContext context) {
    final besideScroll = isDoubleLined ? _insideLines : 0.0;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        isDoubleLined ? TornSheet.linedEdgeRoom : TornSheet.edgeRoom,
        Flexible(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: besideScroll),
            child: _content(
              EdgeInsets.fromLTRB(
                margins.side - besideScroll,
                margins.top,
                margins.side - besideScroll,
                0,
              ),
            ),
          ),
        ),
        if (foot case final foot?)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: margins.besideFoot),
            child: foot,
          ),
        SizedBox(height: margins.bottom),
      ],
    );
    return Tape.onSheet(
      child: isDoubleLined
          ? TornSheet.doubleLined(child: content)
          : TornSheet(child: content),
    );
  }

  Widget _content(EdgeInsets padding) {
    final head = [
      if (name case final name?) ...[
        Display(name, step: margins.nameStep, textAlign: margins.nameAlign),
        SizedBox(height: margins.belowName),
      ],
    ];
    if (isSliver) {
      return ScrollingContent.slivers(
        padding: padding,
        slivers: [
          SliverList.list(children: head),
          child,
        ],
      );
    }
    return ScrollingContent(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [...head, child],
      ),
    );
  }
}
