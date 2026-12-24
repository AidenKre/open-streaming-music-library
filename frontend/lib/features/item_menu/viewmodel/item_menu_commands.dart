import 'package:frontend/features/item_menu/viewmodel/item_actions.dart';

abstract interface class ItemMenuCommands {
  /// Closes the menu and runs its action of this [kind]. Does nothing when the
  /// menu is closed, or when that action is off or no longer offered. Delete
  /// download first asks, through the active prompt.
  void pressAction(ItemActionKind kind);

  void pressDismiss();

  /// The two answers to the question of Delete download. Each does nothing
  /// when no question is open.
  void confirmDeleteDownload();
  void cancelDeleteDownload();
}
