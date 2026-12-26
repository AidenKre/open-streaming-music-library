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
/// [silenceLimit] is how long the server may send nothing, before its answer
/// begins and between two parts of it; an attempt that reaches it has failed,
/// and without [retryAfterSilence] it is the last one.
/// The body of a streamed answer is for whoever reads it to limit.
///
/// [triggerOfflineHook] is the policy-level opt-out for the global
/// network-failure listeners: probes (health check, cover art) want their
/// own failure to NOT flip the app into offline mode.
class RetryPolicy extends ValueEqual {
  final int maxAttempts;
  final Duration baseDelay;
  final Duration maxRetryAfter;
  final Duration silenceLimit;
  final Set<int> retryableStatusCodes;
  final bool triggerOfflineHook;
  final bool retryAfterSilence;

  const RetryPolicy({
    this.maxAttempts = 3,
    this.baseDelay = const Duration(milliseconds: 250),
    this.maxRetryAfter = const Duration(seconds: 10),
    this.silenceLimit = const Duration(seconds: 10),
    this.retryableStatusCodes = const {408, 429, 502, 503, 504},
    this.triggerOfflineHook = true,
    this.retryAfterSilence = true,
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
    Duration? silenceLimit,
    Set<int>? retryableStatusCodes,
    bool? triggerOfflineHook,
  }) {
    return RetryPolicy(
      maxAttempts: maxAttempts ?? this.maxAttempts,
      baseDelay: baseDelay ?? this.baseDelay,
      maxRetryAfter: maxRetryAfter ?? this.maxRetryAfter,
      silenceLimit: silenceLimit ?? this.silenceLimit,
      retryableStatusCodes: retryableStatusCodes ?? this.retryableStatusCodes,
      triggerOfflineHook: triggerOfflineHook ?? this.triggerOfflineHook,
      retryAfterSilence: retryAfterSilence,
    );
  }

  @override
  List<Object?> get fields => [
    maxAttempts,
    baseDelay,
    maxRetryAfter,
    silenceLimit,
    retryableStatusCodes,
    triggerOfflineHook,
    retryAfterSilence,
  ];

  @override
  String toString() =>
      'RetryPolicy(maxAttempts: $maxAttempts, baseDelay: $baseDelay, '
      'maxRetryAfter: $maxRetryAfter, silenceLimit: $silenceLimit, '
      'retryableStatusCodes: $retryableStatusCodes, '
      'triggerOfflineHook: $triggerOfflineHook, '
      'retryAfterSilence: $retryAfterSilence)';
}
