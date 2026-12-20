import 'package:flutter/foundation.dart';

/// A button an empty or error card offers; the page's view model handles it.
/// "Try again" is not one: [ErrorStatus.canRetry] offers it.
enum PageAction {
  uploadFiles,
  browseServer,
  playOffline,
  shuffleDownloaded,
  retrySync,
}

/// What a page has to show in place of, or as, its content. Value-equal.
@immutable
sealed class LoadStatus {
  const LoadStatus();
}

final class LoadingStatus extends LoadStatus {
  const LoadingStatus({this.done, this.total});

  /// Null: unknown.
  final int? done;

  /// Null: unknown.
  final int? total;
}

final class EmptyStatus extends LoadStatus {
  const EmptyStatus({this.message, this.actions = const []});

  /// Null: the page's default empty card.
  final String? message;
  final List<PageAction> actions;
}

final class ErrorStatus extends LoadStatus {
  const ErrorStatus({
    required this.message,
    required this.canRetry,
    this.actions = const [],
  });

  final String message;

  /// Only where retrying can help.
  final bool canRetry;
  final List<PageAction> actions;
}

final class ReadyStatus extends LoadStatus {
  const ReadyStatus();
}
