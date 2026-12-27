import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/ui/common/row_action.dart';

/// Play next and + Queue for the row or card of the item [id], shown while a
/// pointer is over it: none while nothing of it can play, and off while the
/// list [isBusy].
List<RowAction> hoverRowActions(
  String id, {
  required bool canPlay,
  required bool isBusy,
  required void Function(String id, ItemActionKind kind) onPress,
}) => [
  if (canPlay)
    for (final (:kind, :label) in hoverActions)
      RowAction(label: label, enabled: !isBusy, onTap: () => onPress(id, kind)),
];
