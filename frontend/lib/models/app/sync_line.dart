import 'package:frontend/models/app/value_equal.dart';

/// What a page says about the library sync, in one line. The type tells
/// whether another sync, or only a reset of this device, can help.
sealed class SyncLine extends ValueEqual {
  const SyncLine(this.message);

  /// Null: nothing to say.
  final String? message;

  /// Whether the last sync did not go well, whatever helps.
  bool get isFailure => switch (this) {
    NoSyncLine() || SyncingLine() => false,
    SyncFailedLine() || SyncRefusedLine() || ServerRestoredLine() => true,
  };

  @override
  List<Object?> get fields => [message];
}

final class NoSyncLine extends SyncLine {
  const NoSyncLine() : super(null);
}

/// A sync is running.
final class SyncingLine extends SyncLine {
  const SyncingLine() : super(sentence);

  static const sentence = 'Syncing your library…';
}

/// The last sync failed, and the server sent no sentence saying why.
final class SyncFailedLine extends SyncLine {
  const SyncFailedLine() : super(sentence);

  static const sentence = "Couldn't sync your library.";
}

/// The server refused the last sync; [message] is its own sentence. Another
/// sync cannot help until the server is repaired.
final class SyncRefusedLine extends SyncLine {
  const SyncRefusedLine(String super.message);
}

/// Only a reset of this device helps.
final class ServerRestoredLine extends SyncLine {
  const ServerRestoredLine() : super(sentence);

  static const sentence =
      "The server's library looks restored from an older backup. This device "
      "can't sync with it until it is reset.";
}
