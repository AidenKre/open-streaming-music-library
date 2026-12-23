import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';

/// Records what the view of an item menu reports.
class FakeItemMenuCommands implements ItemMenuCommands {
  final calls = <String>[];

  @override
  void pressAction(ItemActionKind kind) => calls.add('press ${kind.name}');

  @override
  void pressDismiss() => calls.add('dismiss');

  @override
  void confirmDeleteDownload() => calls.add('confirm delete');

  @override
  void cancelDeleteDownload() => calls.add('cancel delete');
}
