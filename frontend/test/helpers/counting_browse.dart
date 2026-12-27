import 'package:frontend/ui/browse_controller.dart';

/// Counts the refreshes that a page has asked for.
class CountingBrowse implements BrowseControls {
  int refreshes = 0;

  @override
  Future<void> refreshLibrary() async => refreshes++;
}
