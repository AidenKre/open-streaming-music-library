import 'package:flutter/widgets.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The order of a list as a button with its label, 'Recently added', as wide
/// for every order. A press opens a menu below it at every width: under 'Sort
/// by' all the [sorts], the [chosen] one with the tick.
class OrderButton extends StatelessWidget {
  const OrderButton({
    super.key,
    required this.sorts,
    required this.chosen,
    required this.isWide,
    this.saysSort = false,
    this.isRoomy = false,
    required this.onChosen,
  });

  final List<LibrarySortOption> sorts;

  /// One of the [sorts].
  final LibrarySort chosen;

  final bool isWide;

  /// Whether the label begins with what the button is for: 'Sort: Year'. A
  /// longer order stands alone, so that the label stays on one line.
  final bool saysSort;

  /// Whether there is room for 'Sort: Date added', at every width.
  final bool isRoomy;

  final ValueChanged<LibrarySort> onChosen;

  static const _menuName = 'Sort by';

  /// There is room for 'Recently added'.
  static const _mostLetters = 14;
  static const _mostLettersIfRoomy = 16;

  double get _width {
    if (isRoomy) return 192;
    return isWide ? 196 : 168;
  }

  @override
  Widget build(BuildContext context) {
    final order = sorts.firstWhere((option) => option.sort == chosen).label;
    final named = 'Sort: $order';
    final most = isRoomy ? _mostLettersIfRoomy : _mostLetters;
    return SizedBox(
      width: _width * textScaleOf(context),
      child: Builder(
        builder: (context) => Button(
          label: saysSort && named.length <= most ? named : order,
          opensMenu: true,
          onTap: () => showMenu(
            context,
            anchor: menuAnchorOf(context),
            builder: (_) => _menu,
          ),
        ),
      ),
    );
  }

  Menu get _menu => Menu(
    name: _menuName,
    width: .narrow,
    items: [
      const MenuCaption(_menuName),
      for (final (:sort, :label) in sorts)
        MenuChoice(
          label: label,
          isChosen: sort == chosen,
          onTap: () => onChosen(sort),
        ),
    ],
  );
}

/// [child] with its [name] in small capitals before it, for a wide page.
class NamedControl extends StatelessWidget {
  const NamedControl(
    this.name, {
    super.key,
    required this.nameWidth,
    required this.child,
  });

  /// [order], an [OrderButton], named 'Sort'.
  const NamedControl.order(Widget order, {super.key})
    : name = 'Sort',
      nameWidth = 52,
      child = order;

  final String name;

  /// The room of the [name] at the plain text size.
  final double nameWidth;
  final Widget child;

  /// Twice how far below the middle of the line the name stands.
  static const _belowMiddle = 5.0;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: .min,
    children: [
      Container(
        width: nameWidth * textScaleOf(context),
        padding: EdgeInsets.only(
          left: context.osml.space(.xxs),
          top: _belowMiddle,
        ),
        child: SpacedCapitals(name, ink: .textMuted),
      ),
      Flexible(child: child),
    ],
  );
}
