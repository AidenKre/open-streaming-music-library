/// What the user can do on the page. A command that the state does not offer
/// does nothing.
abstract interface class ExampleCommands {
  /// Opens the album's artist.
  void pressArtist();

  /// Reads again what could not be read.
  void retry();
}
