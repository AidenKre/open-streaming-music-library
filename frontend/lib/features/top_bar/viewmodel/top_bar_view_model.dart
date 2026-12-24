import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

import 'top_bar_commands.dart';
import 'top_bar_state.dart';

/// The connection text and the Shuffle library button of the wide top bar. It
/// is one for all pages and lives as long as the session.
class TopBarViewModel extends ViewModel<TopBarState> implements TopBarCommands {
  @override
  TopBarState build() => throw UnimplementedError();

  @override
  void pressShuffle() => throw UnimplementedError();
}

final topBarStateProvider = NotifierProvider<TopBarViewModel, TopBarState>(
  TopBarViewModel.new,
);

final topBarCommandsProvider = Provider<TopBarCommands>(
  (ref) => ref.watch(topBarStateProvider.notifier),
);
