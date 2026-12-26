/// What the user can do about the edits that need them. A command that the
/// state does not offer does nothing, such as one for an edit that is not
/// listed any more.
///
/// The id of an edit is its `EditIssue.entryId`.
abstract interface class EditIssuesCommands {
  /// Sends the edit in conflict [id] again, on top of the server's version.
  void pressKeepMine(int id);

  /// Drops the edit in conflict [id] for the server's version.
  void pressTakeServer(int id);

  /// Shows the question of the rename [id] and what the merge does.
  void pressReview(int id);

  /// Sends the rename of the question that is shown, which merges the two
  /// artists where another one still has the new name.
  void pressMerge();

  /// Reads again what that merge changes.
  void pressReadMergeAgain();

  /// Gives the artist of the question that is shown the old name back.
  void pressDiscardRename();

  /// Leaves the question that is shown unanswered: goes back to the list, if it
  /// came from there, or closes the sheet.
  void pressDecideLater();

  /// Removes the rejected edit [id].
  void pressDismiss(int id);

  /// Sends the edit [id], which the server could not save, again now.
  void pressTryAgain(int id);

  /// Reads the edits again.
  void retry();

  /// Closes the sheet and changes nothing.
  void close();
}
