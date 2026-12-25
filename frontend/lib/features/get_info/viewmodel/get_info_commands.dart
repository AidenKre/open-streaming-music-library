/// What the user can do on the Get info page of a track. A command that the
/// state does not offer does nothing. While a save runs, that is every one of
/// them but [pressConvert] and [pressBack].
abstract interface class GetInfoCommands {
  /// Starts editing, with nothing changed.
  void pressEdit();

  /// Ends editing and drops the changes, without a question.
  void pressCancel();

  /// Gives the tag [key] the new [value]: an [int] for a number or a year, else
  /// a text; null for a field that was emptied.
  void changeTag(String key, Object? value);

  /// Whether the save is to rewrite the file on the server too.
  void setWritesFile({required bool writesFile});

  /// Saves the changes, after a question where the file is to be rewritten. The
  /// page stays, and is view-only once they are stored on this device.
  void pressSave();

  /// Opens the choice of a format for the track.
  void pressConvert();

  /// Answers whether the page stays for now: when there are unsaved changes,
  /// which it asks about first, and while a save runs. After a yes to the
  /// question the page closes itself.
  bool pressBack();
}
