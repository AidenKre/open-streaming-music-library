import 'package:frontend/models/app/value_equal.dart';

/// A button an empty or error card offers; the page's view model handles it.
/// "Try again" is not one: [ErrorStatus.canRetry] offers it.
enum PageAction {
  uploadFiles,
  browseServer,
  playOffline,
  shuffleDownloaded,
  retrySync,
}

/// What a page has to show in place of, or as, its content.
sealed class LoadStatus extends ValueEqual {
  const LoadStatus();

  /// The buttons that its card offers.
  List<PageAction> get actions => const [];
}

final class LoadingStatus extends LoadStatus {
  const LoadingStatus({this.done, this.total});

  /// Null: unknown.
  final int? done;

  /// Null: unknown.
  final int? total;

  @override
  List<Object?> get fields => [done, total];
}

final class EmptyStatus extends LoadStatus {
  const EmptyStatus({this.message, this.actions = const []});

  /// Null: the page's default empty card.
  final String? message;
  @override
  final List<PageAction> actions;

  @override
  List<Object?> get fields => [message, actions];
}

final class ErrorStatus extends LoadStatus {
  const ErrorStatus({
    required this.message,
    this.reason,
    required this.canRetry,
    this.actions = const [],
  });

  final String message;

  /// Why it failed. Null: not known.
  final String? reason;

  /// Only where retrying can help.
  final bool canRetry;
  @override
  final List<PageAction> actions;

  @override
  List<Object?> get fields => [message, reason, canRetry, actions];
}

final class ReadyStatus extends LoadStatus {
  const ReadyStatus();

  @override
  List<Object?> get fields => const [];
}
