import 'package:frontend/models/app/value_equal.dart';

/// Value object describing how a single [ApiClient] request should retry on
/// transient failures.
///
/// `maxAttempts == 1` means "no retry": the request runs once and any failure
/// converts directly to its typed exception ([ApiException] or
/// [NetworkException]`(attemptsMade: 1)`). For `maxAttempts > 1`, transient
/// HTTP statuses in [retryableStatusCodes] and transport-layer errors are
/// retried with full-jitter exponential backoff anchored on [baseDelay], and
/// a `Retry-After` header (seconds or HTTP-date) overrides the backoff up to
/// [maxRetryAfter].
///
/// [perAttemptTimeout] bounds how long any single attempt may wait for the
/// HTTP response (the underlying request is not actually cancelled — see the
/// note at `ApiClient._runAttempt`).
///
/// [triggerOfflineHook] is the policy-level opt-out for the global
/// network-failure listeners: probes (health check, cover art) want their
/// own failure to NOT flip the app into offline mode.
class RetryPolicy extends ValueEqual {
  final int maxAttempts;
  final Duration baseDelay;
  final Duration maxRetryAfter;
  final Duration perAttemptTimeout;
  final Set<int> retryableStatusCodes;
  final bool triggerOfflineHook;

  const RetryPolicy({
    this.maxAttempts = 3,
    this.baseDelay = const Duration(milliseconds: 250),
    this.maxRetryAfter = const Duration(seconds: 10),
    this.perAttemptTimeout = const Duration(seconds: 10),
    this.retryableStatusCodes = const {408, 429, 502, 503, 504},
    this.triggerOfflineHook = true,
  }) : assert(maxAttempts >= 1, 'maxAttempts must be >= 1');

  /// Default for idempotent GETs: 3 attempts, fires the offline hook on
  /// transport exhaustion.
  static const RetryPolicy standard = RetryPolicy();

  /// Single-attempt policy for non-idempotent mutations (PUT/POST default)
  /// and for health-probe one-shots. Still fires the offline hook unless
  /// explicitly opted out (see `healthCheck`).
  static const RetryPolicy noRetry = RetryPolicy(maxAttempts: 1);

  RetryPolicy copyWith({
    int? maxAttempts,
    Duration? baseDelay,
    Duration? maxRetryAfter,
    Duration? perAttemptTimeout,
    Set<int>? retryableStatusCodes,
    bool? triggerOfflineHook,
  }) {
    return RetryPolicy(
      maxAttempts: maxAttempts ?? this.maxAttempts,
      baseDelay: baseDelay ?? this.baseDelay,
      maxRetryAfter: maxRetryAfter ?? this.maxRetryAfter,
      perAttemptTimeout: perAttemptTimeout ?? this.perAttemptTimeout,
      retryableStatusCodes: retryableStatusCodes ?? this.retryableStatusCodes,
      triggerOfflineHook: triggerOfflineHook ?? this.triggerOfflineHook,
    );
  }

  /// These rules for a request whose failure must not take the app offline.
  RetryPolicy get withoutOfflineHook => throw UnimplementedError();

  @override
  List<Object?> get fields => [
    maxAttempts,
    baseDelay,
    maxRetryAfter,
    perAttemptTimeout,
    retryableStatusCodes,
    triggerOfflineHook,
  ];

  @override
  String toString() =>
      'RetryPolicy(maxAttempts: $maxAttempts, baseDelay: $baseDelay, '
      'maxRetryAfter: $maxRetryAfter, perAttemptTimeout: $perAttemptTimeout, '
      'retryableStatusCodes: $retryableStatusCodes, '
      'triggerOfflineHook: $triggerOfflineHook)';
}
