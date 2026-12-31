/// What the user does with one copy of the pair on screen. A command is given
/// `DuplicateCopy.id`, and does nothing for a copy that is not on screen.
abstract interface class CopyActionsCommands {
  /// Plays the copy, or pauses it or goes on with it. Does nothing without
  /// `CopyActions.canPreview`.
  void pressPreview(String id);

  /// Goes to [position] in the copy, if that is the one that is previewed.
  void seekPreview(String id, Duration position);

  /// Opens the copy's tags. Does nothing without `CopyActions.track`.
  void pressEditTags(String id);

  /// Opens the review of a deletion of this copy alone. Does nothing without
  /// `CopyActionsState.canDelete`.
  void pressDelete(String id);
}
