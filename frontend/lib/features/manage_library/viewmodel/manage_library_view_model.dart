import 'package:frontend/features/manage_library/viewmodel/manage_library_commands.dart';
import 'package:frontend/features/manage_library/viewmodel/manage_library_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:riverpod/riverpod.dart';

/// The Manage library page.
class ManageLibraryViewModel extends ViewModel<ManageLibraryState>
    implements ManageLibraryCommands {
  @override
  ManageLibraryState build() => throw UnimplementedError();

  @override
  void chooseSort(LibrarySort sort) => throw UnimplementedError();

  @override
  void changeSearchText(String text) => throw UnimplementedError();

  @override
  void submitSearchText(String text) => throw UnimplementedError();

  @override
  void clearSearchText() => throw UnimplementedError();

  @override
  void loadMore() => throw UnimplementedError();

  @override
  void pressTryAgain() => throw UnimplementedError();

  @override
  void tapRow(String id) => throw UnimplementedError();

  @override
  void clearSelection() => throw UnimplementedError();

  @override
  void pressReviewDeletion() => throw UnimplementedError();

  @override
  void pressDeletions() => throw UnimplementedError();

  @override
  void pressCheckAgain() => throw UnimplementedError();
}

final manageLibraryStateProvider =
    NotifierProvider.autoDispose<ManageLibraryViewModel, ManageLibraryState>(
      ManageLibraryViewModel.new,
    );

final manageLibraryCommandsProvider =
    Provider.autoDispose<ManageLibraryCommands>(
      (ref) => ref.watch(manageLibraryStateProvider.notifier),
    );
