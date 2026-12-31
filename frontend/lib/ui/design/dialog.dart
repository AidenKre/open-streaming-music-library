import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'button_lines.dart';
import 'dotted_line.dart';
import 'layout.dart';
import 'osml_theme.dart';
import 'panel_paper.dart';
import 'scrolling_content.dart';
import 'torn_sheet.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// What a [Dialog] asks, which decides the sheet it is printed on.
enum DialogKind {
  /// Something to confirm or to fill in, on a plain sheet. On a phone it has 16
  /// pixels of page at each side, otherwise it is 440 pixels wide.
  question,

  /// A list that one entry is picked from, on a [TornSheet.doubleLined]. On a
  /// phone the sheet and what is printed beside it have 16 pixels of page at
  /// each side together, otherwise the sheet is 420 pixels wide. The content
  /// stands 26 pixels inside its sides on a phone and 36 otherwise.
  choiceList,

  /// A question that lists what its confirm deletes, with its name at the left.
  /// On a phone it has 10 pixels of page at each side, otherwise it is 540
  /// pixels wide. Its buttons are those of a [ButtonLines.underList].
  listing,
}

/// A question on a torn sheet of paper with tape at its upper corners, for a
/// centred `PanelRoute`. Its [kind] says how wide it is.
///
/// It is as high as its content, and leaves at least 24 pixels free at the top
/// and at the bottom of the room it is given. Where that is not enough, the
/// [name] and [child] scroll.
class Dialog extends StatelessWidget {
  const Dialog({
    super.key,
    required this.name,
    this.kind = DialogKind.question,
    this.isDestructive = false,
    required this.child,
    this.remark,
    required this.buttons,
  });

  /// Printed in the middle of the head, where it scrolls with [child], and
  /// what a screen reader says when the dialog opens.
  final String name;

  final DialogKind kind;

  /// Whether it asks before something is deleted for good. A dotted line then
  /// stands 14 pixels above the [buttons], and stays there while the content
  /// scrolls.
  final bool isDestructive;

  /// The content, as high as it likes, inside the margins of the paper. It
  /// begins 24 pixels below the [name] on a phone and 16 otherwise, in a
  /// [DialogKind.choiceList] 17 and 15. Below it 18 pixels stay free,
  /// 14 in a [DialogKind.choiceList], before the [buttons] or the 14 pixels
  /// with the dotted line. While it scrolls the 18 stay free, but of the 14 the
  /// upper 8 scroll with it, so that the marks and the second print of its last
  /// frame are not cut off. Content that needs more room there brings it along.
  final Widget child;

  /// What must not be missed: it stays in view 16 pixels below [child], with
  /// the free pixels below it instead; null for none. Where it needs more
  /// than a third of the height the dialog may have, it scrolls on its own.
  final Widget? remark;

  /// They stay in view at the foot of the dialog, each at least 48 pixels high.
  ///
  /// One alone stands in the middle, 180 pixels wide, or wider if it needs
  /// that. In a [DialogKind.choiceList] it is 160 pixels wide on a phone and
  /// 210 otherwise. More of them stand side by side, equally wide; if one needs
  /// more than its share of the width, each has a line of its own, the last one
  /// on top.
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => PanelBox(
    name: name,
    sizeIn: (layout, room) => Size(
      layout.atLeast(.medium) ? _wideWidth : room.width - 2 * _besideOnPhone,
      math.max(0, room.height - 2 * 24),
    ),
    builder: (layout) => Padding(
      padding: _printBeside(layout),
      child: LayoutBuilder(
        builder: (_, room) => PanelPaper(
          margins: _marginsIn(layout),
          isDoubleLined: _isDoubleLined,
          name: name,
          foot: _foot(context, layout, highestRemark: room.maxHeight / 3),
          child: _withRoomBelow(child),
        ),
      ),
    ),
  );

  bool get _isDoubleLined => switch (kind) {
    .question || .listing => false,
    .choiceList => true,
  };

  double get _wideWidth => switch (kind) {
    .question => 440,
    .choiceList => 420,
    .listing => 540,
  };

  double get _besideOnPhone => switch (kind) {
    .question || .choiceList => 16,
    .listing => 10,
  };

  /// The room that the print at the right of the paper takes from its width.
  EdgeInsets _printBeside(OsmlLayout layout) => switch (kind) {
    .question || .listing => EdgeInsets.zero,
    .choiceList => layout.responsive(
      compact: TornSheet.linedPrintRoom,
      medium: EdgeInsets.zero,
    ),
  };

  PaperMargins _marginsIn(OsmlLayout layout) =>
      switch ((kind, layout.atLeast(.medium))) {
        (.question, true) => const PaperMargins.narrow(belowName: 16),
        (.question, false) => const PaperMargins(
          side: 18,
          top: 20,
          bottom: 22,
          belowName: 24,
          nameAlign: .center,
        ),
        (.listing, true) => const PaperMargins(
          side: 40,
          besideFoot: 36,
          top: 30,
          bottom: 32,
          belowName: 16,
          nameStep: .displayEmptyCompact,
        ),
        (.listing, false) => const PaperMargins(
          side: 18,
          top: 28,
          bottom: 16,
          belowName: 14,
        ),
        (.choiceList, true) => const PaperMargins(
          side: 36,
          top: 14,
          bottom: 22,
          belowName: 15,
          nameStep: .displayChoiceList,
          nameAlign: .center,
        ),
        // A scrollbar, which only a mouse shows, comes close to the rows here:
        // the rows are as wide as in the drawing.
        (.choiceList, false) => const PaperMargins(
          side: 26,
          top: 13,
          bottom: 20,
          belowName: 17,
          nameAlign: .center,
        ),
      };

  /// The part of the free pixels below what scrolls that scrolls with it.
  double get _scrolledRoom => switch (kind) {
    .question || .listing => 0,
    .choiceList => 8,
  };

  double _aboveButtons(OsmlLayout layout) => switch (kind) {
    .question => 18,
    .choiceList => 6,
    .listing => layout.responsive(compact: 24, medium: 36),
  };

  Widget _withRoomBelow(Widget scrolled) => Padding(
    padding: EdgeInsets.only(bottom: _scrolledRoom),
    child: scrolled,
  );

  double _loneButtonWidth(OsmlLayout layout) => switch (kind) {
    .question || .listing => 180,
    .choiceList => layout.responsive(compact: 160, medium: 210),
  };

  Widget _lines(OsmlLayout layout) => switch (kind) {
    .listing => ButtonLines.underList(
      isCompact: !layout.atLeast(.medium),
      children: buttons,
    ),
    .question || .choiceList => ButtonLines(
      shareWidth: true,
      spacing: layout.responsive(compact: 12, medium: 14),
      minHeight: 48,
      children: buttons,
    ),
  };

  Widget _foot(
    BuildContext context,
    OsmlLayout layout, {
    required double highestRemark,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (remark case final remark?) ...[
        SizedBox(height: 16 - _scrolledRoom),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: highestRemark),
          child: ScrollingContent(child: _withRoomBelow(remark)),
        ),
      ],
      SizedBox(height: _aboveButtons(layout)),
      if (isDestructive) DottedLine(ink: context.osml.color(.borderStrong)),
      switch (buttons) {
        [final only] => Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: _loneButtonWidth(layout),
              minHeight: 48,
            ),
            child: only,
          ),
        ),
        _ => _lines(layout),
      },
    ],
  );
}
