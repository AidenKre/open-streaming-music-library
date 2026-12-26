import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tick_box.dart';

import 'row_action.dart';
import 'row_ground.dart';

/// What the drawing of a row depends on besides its item.
@immutable
class RowInput {
  const RowInput({
    required this.isWide,
    required this.isHovered,
    required this.isFocused,
    required this.isPressed,
    required this.onMore,
  });

  /// Whether the layout is not compact.
  final bool isWide;
  final bool isHovered;

  /// Whether the keyboard focus is on the row or on a button in it.
  final bool isFocused;
  final bool isPressed;

  /// Null for a row without '...'.
  final ValueChanged<Rect>? onMore;

  /// Whether the row shows its actions.
  bool get isActive => isHovered || isFocused;

  /// Whether there is room for '...' while the user picks or not. A compact row
  /// gives it up while the user [isPicking].
  bool hasMoreWhile({required bool isPicking}) =>
      onMore != null && (isWide || !isPicking);

  /// Whether '...' is seen in its room: [always], or while the row is active,
  /// but never while the user [isPicking].
  bool showsMore({required bool always, required bool isPicking}) =>
      !isPicking && (always || isActive);

  /// How strongly a row with [tickBox] stands out from the page.
  RowEmphasis emphasisOf(TickBoxLook? tickBox) {
    if (tickBox == .ticked) return .full;
    return isHovered ? .faint : .none;
  }

  /// How far inside a row with a cover its ground stands.
  EdgeInsets get groundInsetsBesideCover =>
      isWide ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: 6);
}

/// Takes the presses of the row of the item [id] and speaks for it, and hands
/// [builder] what it needs to draw the row.
class RowPress extends StatelessWidget {
  const RowPress({
    super.key,
    required this.id,
    required this.spokenText,
    required this.tickBox,
    required this.takesTap,
    required this.actions,
    required this.onTap,
    required this.onLongPress,
    required this.onRightClick,
    required this.onMore,
    required this.builder,
  });

  final String id;
  final String spokenText;
  final TickBoxLook? tickBox;

  /// Whether a tap is reported. A row that takes none still has its menu.
  final bool takesTap;
  final List<RowAction> actions;
  final ValueChanged<String> onTap;

  /// Also called for the screen reader's 'More actions'.
  final RowMenuCallback? onLongPress;
  final RowMenuCallback? onRightClick;
  final RowMenuCallback? onMore;
  final Widget Function(RowInput input) builder;

  @override
  Widget build(BuildContext context) {
    PressAtCallback? asking(RowMenuCallback? menu) => menu == null
        ? null
        : (place) => menu(
            id,
            place == null ? menuAnchorOf(context) : place & Size.zero,
          );

    final longPress = asking(onLongPress);
    return OsmlTextScaleCap(
      child: OsmlLayoutBuilder(
        builder: (_, layout) => Pressable(
          enabled:
              takesTap ||
              onLongPress != null ||
              onRightClick != null ||
              onMore != null ||
              actions.isNotEmpty,
          onTap: () {
            if (takesTap) onTap(id);
          },
          onLongPress: longPress,
          onRightClick: asking(onRightClick),
          builder: (_, states) => Semantics(
            label: spokenText,
            checked: tickBox?.isTicked,
            customSemanticsActions: longPress == null
                ? null
                : {
                    const CustomSemanticsAction(label: 'More actions'): () =>
                        longPress(null),
                  },
            child: builder(
              RowInput(
                isWide: layout.atLeast(.medium),
                isHovered: states.contains(WidgetState.hovered),
                isFocused: states.contains(WidgetState.focused),
                isPressed: takesTap && states.contains(WidgetState.pressed),
                onMore: switch (onMore) {
                  null => null,
                  final menu => (button) => menu(id, button),
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
