/// What the user can do while the app is not yet open, and with the signed-in
/// session. A command that does not fit the state does nothing, and so does
/// one pressed while another one, or its question, is still out.
abstract interface class AuthCommands {
  /// The address field now holds [address]. Not a press: it counts while
  /// another command is out.
  void typeAddress(String address);

  /// Connects to the server at [address].
  Future<void> connect(String address);

  Future<void> signIn(String username, String password);

  /// Creates an account on the server and signs in.
  Future<void> register(String username, String password, String confirmation);

  /// Opens Create account, and asks the server whether it takes new accounts
  /// when that is not known.
  void pressCreateAccount();

  void pressHaveAccount();

  /// From signing in back to connecting.
  void changeServer();

  /// Asks first only when unsent work would be dropped.
  Future<void> logOut();

  /// Logs out, and keeps the unsent uploads and deletions for the same user's
  /// next sign-in.
  Future<void> logOutKeepingUnsent();

  /// Asks, then removes the data on this device and leaves the server.
  Future<void> disconnect();

  /// Asks, then removes the data on this device. In front of a different
  /// server the app connects to the same address again; on a database of
  /// another version it asks and does what [disconnect] does.
  Future<void> reset();

  /// Reads the saved session again after it could not be read.
  Future<void> tryAgain();

  /// Drops the stored sign-in that cannot be read, to sign in again.
  Future<void> logInAgain();

  /// The user has read that a reset was only partly done.
  Future<void> acknowledgeReset();
}
