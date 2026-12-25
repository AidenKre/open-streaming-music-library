import 'package:frontend/features/duplicates/viewmodel/copy_actions_commands.dart';
import 'package:frontend/features/duplicates/viewmodel/copy_actions_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// What can be done with one copy of the pair on screen.
class CopyActionsViewModel extends ViewModel<CopyActionsState>
    implements CopyActionsCommands {
  @override
  CopyActionsState build() => throw UnimplementedError();

  @override
  void pressPreview(String id) => throw UnimplementedError();

  @override
  void seekPreview(String id, Duration position) => throw UnimplementedError();

  @override
  void pressEditTags(String id) => throw UnimplementedError();

  @override
  void pressDelete(String id) => throw UnimplementedError();
}

final copyActionsStateProvider =
    NotifierProvider.autoDispose<CopyActionsViewModel, CopyActionsState>(
      CopyActionsViewModel.new,
    );

final copyActionsCommandsProvider = Provider.autoDispose<CopyActionsCommands>(
  (ref) => ref.watch(copyActionsStateProvider.notifier),
);
