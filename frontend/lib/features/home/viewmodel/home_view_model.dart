import 'package:frontend/features/home/viewmodel/home_commands.dart';
import 'package:frontend/features/home/viewmodel/home_state.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// Home. It lives as long as the session.
class HomeViewModel extends ViewModel<HomeState> implements HomeCommands {
  @override
  HomeState build() => throw UnimplementedError();

  @override
  void pressSearch() => throw UnimplementedError();

  @override
  void pressSettings() => throw UnimplementedError();

  @override
  void pressShortcut(HomeShortcut shortcut) => throw UnimplementedError();

  @override
  void pressDownloadedChip() => throw UnimplementedError();

  @override
  void pressRecentlyAdded() => throw UnimplementedError();

  @override
  void pressShuffleLibrary() => throw UnimplementedError();

  @override
  void pressRefresh() => throw UnimplementedError();

  @override
  void pressAction(PageAction action) => throw UnimplementedError();

  @override
  void setHomeVisible(bool visible) => throw UnimplementedError();
}

final homeStateProvider = NotifierProvider<HomeViewModel, HomeState>(
  HomeViewModel.new,
);

final homeCommandsProvider = Provider<HomeCommands>(
  (ref) => ref.watch(homeStateProvider.notifier),
);
