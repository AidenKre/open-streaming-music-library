import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/design/bottom_bar_ground.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

import 'row_action.dart';
import 'select_bar_buttons.dart';
import 'select_bar_texts.dart';

/// What the last button of a [SelectBar] does.
enum SelectBarExit {
  /// Leaves the select mode.
  cancel('Cancel', sign: .close),

  /// Empties the selection.
  clear('Clear');

  const SelectBarExit(this.label, {this.sign});

  final String label;
  final OsmlSign? sign;
}

/// The button beside the actions of a [SelectBar] that opens a menu. [onTap] is
/// given where that button stands on the screen.
typedef SelectBarMenu = ({
  String spokenLabel,
  void Function(Rect anchor) onTap,
});

/// The bar of a page in select mode, for the bottom slot of the page: how much
/// is selected and what can be done with it. It draws the ground under itself
/// and is as wide as the room it is given.
///
/// On a compact layout the texts stand beside the button of the [exit], and
/// the [actions] and the [menu] under them, over the whole width. The actions
/// share their line equally; those that do not fit with their label in one line
/// go on in the next one, in the same order. The [destructive] action has the
/// last line for itself.
///
/// On a wide layout all of them stand in one line, with the button of the
/// [exit] at the right end and the [destructive] action before it. Where that
/// line is too short, they go on in more lines too.
///
/// While nothing is selected, only the button of the [exit] can be pressed. A
/// screen reader says what is selected each time it changes.
class SelectBar extends StatelessWidget {
  const SelectBar({
    super.key,
    required this.count,
    this.selectedText,
    this.secondLine,
    this.offReason,
    required this.actions,
    this.menu,
    this.destructive,
    required this.exit,
    required this.onExit,
  }) : assert(actions.length > 0, 'A select bar needs an action.');

  /// How many are selected.
  final int count;

  /// What is selected where a number alone does not say it: '3 albums + 4
  /// tracks'. Null for '3 selected'. It goes on in more lines and is never cut.
  final String? selectedText;

  /// More about the selection, in one line that is cut with '…'. Null for none.
  final String? secondLine;

  /// Why [actions] are off that the selection could have, a sentence on as many
  /// lines as it needs. Null while nothing is in the way.
  final String? offReason;

  /// The first one is the main one.
  final List<RowAction> actions;

  /// Stands after the [actions], with [OsmlSign.openMenu] in the place of a
  /// label.
  final SelectBarMenu? menu;

  /// What cannot be undone: 'Delete 41 downloads'.
  final RowAction? destructive;

  final SelectBarExit exit;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: OsmlLayoutBuilder(
      builder: (_, layout) =>
          layout.atLeast(.wide) ? _WideBar(this) : _CompactBar(this),
    ),
  );

  String get _countText => selectedText ?? '${formatCount(count)} selected';

  Widget _button(RowAction action, ButtonKind kind) => Button(
    label: action.label,
    sign: action.sign,
    kind: kind,
    enabled: count > 0 && action.enabled,
    onTap: action.onTap,
  );

  List<Widget> get _actionButtons => [
    for (final (index, action) in actions.indexed)
      _button(action, index == 0 ? .primary : .outlined),
  ];

  Widget? get _menuButton => switch (menu) {
    null => null,
    (:final spokenLabel, :final onTap) => Builder(
      builder: (context) => Button.signOnly(
        sign: .openMenu,
        label: spokenLabel,
        enabled: count > 0,
        onTap: () => onTap(menuAnchorOf(context)),
      ),
    ),
  };

  Widget? get _destructiveButton => switch (destructive) {
    null => null,
    final action => _button(action, .destructive),
  };

  /// As wide as it needs, but at least [minWidth].
  Widget _exitButton({required double minWidth}) => Container(
    height: selectBarButtonHeight,
    constraints: BoxConstraints(minWidth: minWidth),
    child: Button(
      label: exit.label,
      sign: exit.sign,
      kind: .quiet,
      onTap: onExit,
    ),
  );
}

class _CompactBar extends StatelessWidget {
  const _CompactBar(this.bar);

  final SelectBar bar;

  /// Between the top of the bar and its paper.
  static const _abovePaper = 9.0;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.osml.color(.background),
    child: Padding(
      padding: const EdgeInsets.only(top: _abovePaper),
      child: BottomBarGround(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16 - _abovePaper, 16, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  Expanded(
                    child: SelectBarTexts(
                      selected: bar._countText,
                      secondLine: bar.secondLine,
                      offReason: bar.offReason,
                      isWide: false,
                    ),
                  ),
                  bar._exitButton(minWidth: 116),
                ],
              ),
              const SizedBox(height: 8),
              WrappingButtonLines(
                actions: bar._actionButtons,
                menu: bar._menuButton,
              ),
              if (bar._destructiveButton case final button?) ...[
                const SizedBox(height: WrappingButtonLines.gap),
                WrappingButtonLines(actions: [button]),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

class _WideBar extends StatelessWidget {
  const _WideBar(this.bar);

  final SelectBar bar;

  /// Between two buttons, and between the texts and the buttons.
  static const _gap = 14.0;

  @override
  Widget build(BuildContext context) => BottomBarGround(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(44, 0, 40, 12),
      child: LayoutBuilder(
        builder: (context, room) {
          final leastTexts = 200 * textScaleOf(context);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: _gap,
            children: [
              Expanded(
                child: SelectBarTexts(
                  selected: bar._countText,
                  secondLine: bar.secondLine,
                  offReason: bar.offReason,
                  isWide: true,
                ),
              ),
              Container(
                padding: const EdgeInsets.only(top: 18),
                constraints: BoxConstraints(
                  maxWidth: math.max(0, room.maxWidth - leastTexts - _gap),
                ),
                child: _buttons,
              ),
            ],
          );
        },
      ),
    ),
  );

  Widget get _buttons => Wrap(
    alignment: WrapAlignment.end,
    spacing: _gap,
    runSpacing: WrappingButtonLines.gap,
    children: [
      for (final button in bar._actionButtons) RoomyButton(child: button),
      if (bar._menuButton case final menu?)
        SizedBox(width: 52, height: selectBarButtonHeight, child: menu),
      if (bar._destructiveButton case final button?) RoomyButton(child: button),
      bar._exitButton(minWidth: 130),
    ],
  );
}
