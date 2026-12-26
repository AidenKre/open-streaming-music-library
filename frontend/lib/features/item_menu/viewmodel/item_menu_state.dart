import 'package:frontend/features/item_menu/viewmodel/item_actions.dart';
import 'package:frontend/models/app/value_equal.dart';

/// What the item menu says about its item above the actions.
final class ItemMenuHead extends ValueEqual {
  const ItemMenuHead({required this.title, this.subtitle, this.coverArtId});

  final String title;

  /// The known facts of the second line; null when none is known.
  final String? subtitle;
  final int? coverArtId;

  @override
  List<Object?> get fields => [title, subtitle, coverArtId];
}

final class ItemMenuState extends ValueEqual {
  ItemMenuState({
    required this.head,
    required List<ItemAction> actions,
    required this.isAnchored,
    required this.isOpen,
  }) : actions = List.unmodifiable(actions);

  /// Null until the item has been read.
  final ItemMenuHead? head;
  final List<ItemAction> actions;

  /// Whether the menu stands at the row it was opened from; else it is a sheet.
  final bool isAnchored;

  /// False once an action was pressed, the menu was dismissed, or the item has
  /// left the library. It never turns true again.
  final bool isOpen;

  @override
  List<Object?> get fields => [head, actions, isAnchored, isOpen];
}
