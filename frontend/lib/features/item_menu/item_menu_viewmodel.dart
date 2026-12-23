import 'package:frontend/features/item_menu/viewmodel/item_actions.dart';
import 'package:frontend/features/item_menu/viewmodel/item_menu_state.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

export 'package:frontend/features/item_menu/viewmodel/item_actions.dart';
export 'package:frontend/features/item_menu/viewmodel/item_menu_state.dart';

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

/// The menu of one item. It outlives the menu while its question is open.
class ItemMenuViewModel extends ViewModel<ItemMenuState>
    implements ItemMenuCommands {
  ItemMenuViewModel(this.subject);

  final ItemMenuSubject subject;

  @override
  ItemMenuState build() => throw UnimplementedError();

  @override
  void pressAction(ItemActionKind kind) => throw UnimplementedError();

  @override
  void pressDismiss() => throw UnimplementedError();

  @override
  void confirmDeleteDownload() => throw UnimplementedError();

  @override
  void cancelDeleteDownload() => throw UnimplementedError();
}

final itemMenuProvider = NotifierProvider.autoDispose
    .family<ItemMenuViewModel, ItemMenuState, ItemMenuSubject>(
      ItemMenuViewModel.new,
    );

final itemMenuCommandsProvider = Provider.autoDispose
    .family<ItemMenuCommands, ItemMenuSubject>(
      (ref, subject) => ref.watch(itemMenuProvider(subject).notifier),
    );
