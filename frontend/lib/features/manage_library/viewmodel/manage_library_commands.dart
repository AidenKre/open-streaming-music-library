import 'package:frontend/models/library_sort.dart';

/// What the person does on the Manage library page. A command that the state
/// does not offer does nothing.
abstract interface class ManageLibraryCommands {
  /// Orders the list by [sort], one of `ManageLibraryState.sorts`.
  void chooseSort(LibrarySort sort);

  /// The search field now holds [text]. It counts once the typing pauses.
  void changeSearchText(String text);

  /// The search field holds [text], which counts at once.
  void submitSearchText(String text);

  /// Ends the search at once.
  void clearSearchText();

  /// Asks for more rows. Ignored until those asked for before are there, after
  /// the last row and after a failed read.
  void loadMore();

  /// Reads the list again after a failed read. Its rows stay meanwhile.
  void pressTryAgain();

  /// Picks the shown track [id], or takes the pick back.
  void tapRow(String id);

  /// Takes every pick back.
  void clearSelection();

  /// Opens the review of the deletion of what is picked.
  void pressReviewDeletion();

  /// Opens the deletion history.
  void pressDeletions();

  /// Asks the server again whether it allows deletion.
  void pressCheckAgain();
}
