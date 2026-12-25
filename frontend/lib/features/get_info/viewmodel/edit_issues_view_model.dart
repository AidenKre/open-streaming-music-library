import 'package:frontend/features/get_info/viewmodel/edit_issues_commands.dart';
import 'package:frontend/features/get_info/viewmodel/edit_issues_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// The edits that need the person, for as long as their sheet is open.
class EditIssuesViewModel extends ViewModel<EditIssuesState>
    implements EditIssuesCommands {
  @override
  EditIssuesState build() => throw UnimplementedError();

  @override
  void pressKeepMine(int id) => throw UnimplementedError();

  @override
  void pressTakeServer(int id) => throw UnimplementedError();

  @override
  void pressReview(int id) => throw UnimplementedError();

  @override
  void pressMerge() => throw UnimplementedError();

  @override
  void pressDiscardRename() => throw UnimplementedError();

  @override
  void pressDecideLater() => throw UnimplementedError();

  @override
  void pressDismiss(int id) => throw UnimplementedError();

  @override
  void pressTryAgain(int id) => throw UnimplementedError();

  @override
  void retry() => throw UnimplementedError();

  @override
  void close() => throw UnimplementedError();
}

final editIssuesStateProvider =
    NotifierProvider.autoDispose<EditIssuesViewModel, EditIssuesState>(
      EditIssuesViewModel.new,
    );

final editIssuesCommandsProvider = Provider.autoDispose<EditIssuesCommands>(
  (ref) => ref.watch(editIssuesStateProvider.notifier),
);
