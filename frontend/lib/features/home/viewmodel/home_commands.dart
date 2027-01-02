import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/models/app/load_status.dart';

/// What the user does on Home, outside its sections.
abstract interface class HomeCommands {
  void pressSearch();
  void pressSettings();
  void pressShortcut(HomeShortcut shortcut);
  void pressDownloadedChip();

  /// See all of the Recently added section, and the link that stands for the
  /// section on a narrower page.
  void pressRecentlyAdded();

  void pressShuffleLibrary();
  Future<void> pressRefresh();

  /// A button of the card that stands for the library.
  void pressAction(PageAction action);

  void setHomeVisible(bool visible);
}
