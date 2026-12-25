import 'package:frontend/features/manage_library/viewmodel/deletions_commands.dart';
import 'package:frontend/features/manage_library/viewmodel/deletions_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// The deletions of the signed-in user: those under way and the receipts.
class DeletionsViewModel extends ViewModel<DeletionsState>
    implements DeletionsCommands {
  @override
  DeletionsState build() => throw UnimplementedError();

  @override
  void openUnfinished(String id) => throw UnimplementedError();

  @override
  void openReceipt(String id) => throw UnimplementedError();

  @override
  void closeDetails(String id) => throw UnimplementedError();

  @override
  void pressDetailsTryAgain(String id) => throw UnimplementedError();

  @override
  void pressDismiss(String id) => throw UnimplementedError();

  @override
  void loadMore() => throw UnimplementedError();

  @override
  void pressTryAgain() => throw UnimplementedError();
}

final deletionsStateProvider =
    NotifierProvider.autoDispose<DeletionsViewModel, DeletionsState>(
      DeletionsViewModel.new,
    );

final deletionsCommandsProvider = Provider.autoDispose<DeletionsCommands>(
  (ref) => ref.watch(deletionsStateProvider.notifier),
);
