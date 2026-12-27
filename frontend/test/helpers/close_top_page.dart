import 'package:frontend/models/app/navigation.dart';
import 'package:riverpod/riverpod.dart';

/// Closes the top page of the shown tab, which is not at its root.
void closeTopPage(ProviderContainer container) {
  final state = container.read(navigationProvider);
  container
      .read(navigationCommandsProvider)
      .close(state.openPagesOf(state.tab).last);
}
