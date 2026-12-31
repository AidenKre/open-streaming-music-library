/// What each page of changes tells about the start of the server behind it.
abstract class ServerStartFacts {
  const ServerStartFacts({this.startMark, this.isRestored = false});

  /// The mark of the server's current run; null when the answer carried none.
  final String? startMark;

  /// The server does not know the mark it was sent: it was restored from an
  /// older copy, and the page holds nothing.
  final bool isRestored;
}
