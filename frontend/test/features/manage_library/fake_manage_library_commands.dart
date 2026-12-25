import 'package:frontend/features/manage_library/deletions_viewmodel.dart';
import 'package:frontend/features/manage_library/manage_library_viewmodel.dart';
import 'package:frontend/models/library_sort.dart';

/// Records every command that the Manage library page sends, for widget tests
/// that override `manageLibraryCommandsProvider`.
class FakeManageLibraryCommands implements ManageLibraryCommands {
  final calls = <String>[];

  @override
  void chooseSort(LibrarySort sort) => calls.add('sort ${sort.name}');

  @override
  void changeSearchText(String text) => calls.add('change search text $text');

  @override
  void submitSearchText(String text) => calls.add('submit search text $text');

  @override
  void clearSearchText() => calls.add('clear search text');

  @override
  void loadMore() => calls.add('load more');

  @override
  void pressTryAgain() => calls.add('try again');

  @override
  void tapRow(String id) => calls.add('tap $id');

  @override
  void clearSelection() => calls.add('clear selection');

  @override
  void pressReviewDeletion() => calls.add('review deletion');

  @override
  void pressDeletions() => calls.add('deletions');

  @override
  void pressCheckAgain() => calls.add('check again');
}

/// Records every command that the Deletions page sends, for widget tests that
/// override `deletionsCommandsProvider`.
class FakeDeletionsCommands implements DeletionsCommands {
  final calls = <String>[];

  @override
  void openUnfinished(String id) => calls.add('open unfinished $id');

  @override
  void openReceipt(String id) => calls.add('open receipt $id');

  @override
  void closeDetails(String id) => calls.add('close $id');

  @override
  void pressDetailsTryAgain(String id) => calls.add('try $id again');

  @override
  void pressDismiss(String id) => calls.add('dismiss $id');

  @override
  void loadMore() => calls.add('load more');

  @override
  void pressTryAgain() => calls.add('try again');
}
