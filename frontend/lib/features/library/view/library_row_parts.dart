import 'package:flutter/foundation.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/row_action.dart';

/// The key of the row or card of the item [id], a `LibraryRow.id`.
Key libraryRowKey(String id) => ValueKey('library.row.$id');

/// Play next and + Queue for [row], which it shows while a pointer is over it:
/// none while nothing of it can play, and off while the state is busy.
List<RowAction> libraryRowActions(
  LibraryRow row, {
  required LibraryState state,
  required LibraryCommands commands,
}) => [
  if (row.canPlay)
    for (final (:kind, :label) in hoverActions)
      RowAction(
        label: label,
        enabled: !state.isBusy,
        onTap: () => commands.pressRowAction(row.id, kind),
      ),
];
