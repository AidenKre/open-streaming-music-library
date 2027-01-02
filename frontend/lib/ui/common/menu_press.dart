import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/pressable.dart';

/// Reports a long press or a right-click as where its [menu] belongs: the
/// pressed place, and all of [context] for a key and a screen reader. Null
/// without a [menu].
PressAtCallback? pressForMenu(BuildContext context, ValueChanged<Rect>? menu) =>
    menu == null
    ? null
    : (place) =>
          menu(place == null ? menuAnchorOf(context) : place & Size.zero);

/// The screen reader's way to the menu of [longPress].
Map<CustomSemanticsAction, VoidCallback>? moreActionsOf(
  PressAtCallback? longPress,
) => longPress == null
    ? null
    : {
        const CustomSemanticsAction(label: 'More actions'): () =>
            longPress(null),
      };
