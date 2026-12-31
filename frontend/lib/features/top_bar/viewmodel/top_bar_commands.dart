/// What the user can do in the wide top bar.
abstract interface class TopBarCommands {
  /// Plays every track of the library in a random order, whatever the page
  /// below shows; offline every one that is on this device. Does nothing while
  /// the state offers no shuffle, has a reason why it is off, or is busy.
  void pressShuffle();
}
