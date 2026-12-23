import 'package:flutter/widgets.dart';

import 'display.dart';
import 'layout.dart';
import 'scrollbar.dart';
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

  /// How wide the panel is and how high it may be in the room it is given.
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
            child: SizedBox(width: size.width, child: builder(layout)),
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

  /// Below the [TornSheet.edgeRoom].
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
    required this.foot,
  });

  final PaperMargins margins;

  /// Printed at the head, where it scrolls with [child]; null for none.
  final String? name;
  final Widget child;

  /// What stays in view below [child]; null for nothing.
  final Widget? foot;

  @override
  Widget build(BuildContext context) => Tape.onSheet(
    child: TornSheet(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TornSheet.edgeRoom,
          Flexible(
            child: PanelScroll(
              padding: EdgeInsets.fromLTRB(
                margins.side,
                margins.top,
                margins.side,
                0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (name case final name?) ...[
                    Display(
                      name,
                      step: margins.nameStep,
                      textAlign: margins.nameAlign,
                    ),
                    SizedBox(height: margins.belowName),
                  ],
                  child,
                ],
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
      ),
    ),
  );
}

/// The part of a panel that scrolls where it does not fit.
class PanelScroll extends StatefulWidget {
  const PanelScroll({
    super.key,
    this.padding = EdgeInsets.zero,
    required this.child,
  });

  final EdgeInsets padding;
  final Widget child;

  @override
  State<PanelScroll> createState() => _PanelScrollState();
}

class _PanelScrollState extends State<PanelScroll> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OsmlScrollbar(
    controller: _controller,
    shownAtFirst: false,
    child: SingleChildScrollView(
      controller: _controller,
      padding: widget.padding,
      child: widget.child,
    ),
  );
}
