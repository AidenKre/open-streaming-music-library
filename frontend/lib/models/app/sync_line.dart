import 'package:frontend/models/app/value_equal.dart';

/// What a page says about the library sync, in one line. The type names the
/// one button the line offers, if any.
sealed class SyncLine extends ValueEqual {
  const SyncLine(this.message);

  /// Null: nothing to say.
  final String? message;

  @override
  List<Object?> get fields => throw UnimplementedError();
}

final class NoSyncLine extends SyncLine {
  const NoSyncLine() : super(null);
}

/// A sync is running; no button.
final class SyncingLine extends SyncLine {
  const SyncingLine() : super(sentence);

  static const sentence = 'Syncing your library…';
}

/// The last sync failed and another may succeed; the button is "Try again".
final class SyncFailedLine extends SyncLine {
  const SyncFailedLine() : super(sentence);

  static const sentence = "Couldn't sync your library.";
}

/// The server refused the last sync and said, in its own [message], why
/// another cannot help; no button.
final class SyncRefusedLine extends SyncLine {
  const SyncRefusedLine(String super.message);
}

/// Only a reset of this device helps; the button opens Settings.
final class ServerRestoredLine extends SyncLine {
  const ServerRestoredLine() : super(sentence);

  static const sentence =
      "The server's library looks restored from an older backup. This device "
      "can't sync with it until it is reset.";
}
