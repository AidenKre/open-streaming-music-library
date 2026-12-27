import 'package:frontend/models/app/value_equal.dart';

/// What a page says about the library sync, in one line. The type tells
/// whether another sync, or only a reset of this device, can help.
sealed class SyncLine extends ValueEqual {
  const SyncLine();

  /// Null: nothing to say.
  String? get message;

  /// Whether the last sync failed, for good or not.
  bool get isFailure => switch (this) {
    NoSyncLine() || SyncingLine() => false,
    SyncFailedLine() || SyncRefusedLine() || ServerRestoredLine() => true,
  };

  @override
  List<Object?> get fields => [message];
}

final class NoSyncLine extends SyncLine {
  const NoSyncLine();

  @override
  String? get message => null;
}

/// A sync is running.
final class SyncingLine extends SyncLine {
  const SyncingLine();

  @override
  String get message => sentence;

  static const sentence = 'Syncing your library…';
}

/// The last sync failed, and the server sent no sentence saying why.
final class SyncFailedLine extends SyncLine {
  const SyncFailedLine();

  @override
  String get message => sentence;

  static const sentence = "Couldn't sync your library.";
}

/// The server refused the last sync; [message] is its own sentence. Another
/// sync cannot help until the server is repaired.
final class SyncRefusedLine extends SyncLine {
  const SyncRefusedLine(this.message);

  @override
  final String message;
}

/// Only a reset of this device helps.
final class ServerRestoredLine extends SyncLine {
  const ServerRestoredLine();

  @override
  String get message => sentence;

  static const sentence =
      "The server's library looks restored from an older backup. This device "
      "can't sync with it until it is reset.";
}
