/// What the user does with the review of a deletion. All of it does nothing
/// once the review is closed, and while the deletion is being sent.
abstract interface class DeletionReviewCommands {
  /// Takes over the server's version of the track [id] and asks for a new
  /// preview. Does nothing for a track without
  /// `ReviewedTrack.offersRefresh`.
  void pressRefresh(String id);

  /// Takes the track [id] out and asks for a preview of the others. The review
  /// closes with the last one.
  void pressRemove(String id);

  /// Asks for a new preview after one that failed or was dropped.
  void pressReviewAgain();

  void typeNumber(String text);

  /// Hands over the deletion of what is on screen. Does nothing without
  /// `DeletionReviewState.canDelete`.
  void pressDelete();

  /// Closes the review and sends nothing.
  void pressCancel();
}
