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

  @override
  bool operator ==(Object other) =>
      other is LoadingStatus && other.done == done && other.total == total;

  @override
  int get hashCode => Object.hash(LoadingStatus, done, total);
}

final class EmptyStatus extends LoadStatus {
  const EmptyStatus({this.message, this.actions = const []});

  /// Null: the page's default empty card.
  final String? message;
  final List<PageAction> actions;

  @override
  bool operator ==(Object other) =>
      other is EmptyStatus &&
      other.message == message &&
      listEquals(other.actions, actions);

  @override
  int get hashCode =>
      Object.hash(EmptyStatus, message, Object.hashAll(actions));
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

  @override
  bool operator ==(Object other) =>
      other is ErrorStatus &&
      other.message == message &&
      other.canRetry == canRetry &&
      listEquals(other.actions, actions);

  @override
  int get hashCode =>
      Object.hash(ErrorStatus, message, canRetry, Object.hashAll(actions));
}

final class ReadyStatus extends LoadStatus {
  const ReadyStatus();

  @override
  bool operator ==(Object other) => other is ReadyStatus;

  @override
  int get hashCode => (ReadyStatus).hashCode;
}
