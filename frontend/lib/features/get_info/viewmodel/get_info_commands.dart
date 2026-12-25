/// What the user can do on the Get info page of a track, an album or
/// an artist. A command that the
/// state does not offer does nothing. While a save runs, that is every one of
/// them but [pressConvert] and [pressBack].
abstract interface class GetInfoCommands {
  /// Starts editing, with nothing changed.
  void pressEdit();

  /// Ends editing and drops the changes, without a question.
  void pressCancel();

  /// Gives the tag [key] the new [value]: an [int] for a number or a year, else
  /// a text; null for a field that was emptied. A tag that differs among the
  /// tracks of an album cannot be cleared on all of them: emptied, it is each
  /// track's own again.
  void changeTag(String key, Object? value);

  /// Whether the save is to rewrite the files on the server too.
  void setWritesFile({required bool writesFile});

  /// Saves the changes, after a question where files are to be rewritten,
  /// and one where two artists would be merged. The
  /// page stays, and is view-only once they are stored on this device.
  void pressSave();

  /// Opens the choice of a format for the tracks.
  void pressConvert();

  /// Answers true where the page must stay: while a save runs, and with unsaved
  /// changes, which it asks about first. A yes to that question closes the
  /// page.
  bool pressBack();
}
