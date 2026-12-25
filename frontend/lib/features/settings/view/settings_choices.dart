import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/sheet.dart';

/// Offers the labels of [control]: in a menu at the button that [context] is
/// of, or on a page that is not [isWide] in a sheet from the bottom.
void openChoices(
  BuildContext context, {
  required bool isWide,
  required String title,
  required ChoiceControl control,
  required ValueChanged<int> onChosen,
}) {
  final items = [
    MenuCaption(title),
    for (final (index, label) in control.labels.indexed)
      MenuChoice(
        label: label,
        isChosen: index == control.chosenIndex,
        onTap: () => onChosen(index),
      ),
  ];
  unawaited(
    isWide
        ? showMenu(
            context,
            anchor: menuAnchorOf(context),
            builder: (_) => Menu(name: title, width: .narrow, items: items),
          )
        : showPanel<void>(
            context,
            place: .bottom,
            builder: (_) => Sheet(name: title, child: MenuItems(items)),
          ),
  );
}
