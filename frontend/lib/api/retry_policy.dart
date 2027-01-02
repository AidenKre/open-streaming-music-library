/// How a single [ApiClient] request tries again on transient failures.
///
/// `maxAttempts == 1` means "no retry": the request runs once and any failure
/// converts directly to its typed exception ([ApiException] or
/// [NetworkException]`(attemptsMade: 1)`). For `maxAttempts > 1`, transient
/// HTTP statuses in [retryableStatusCodes] and transport-layer errors are
/// retried with full-jitter exponential backoff anchored on [baseDelay], and
/// a `Retry-After` header (whole seconds) overrides the backoff up to
/// [maxRetryAfter].
///
/// [silenceLimit] is how long the server may send nothing, before its answer
/// begins and between two parts of it; an attempt that reaches it has failed.
/// The body of a streamed answer is for whoever reads it to limit.
///
/// [triggerOfflineHook] is the policy-level opt-out for the global
/// network-failure listeners: probes (health check, cover art) want their
/// own failure to NOT flip the app into offline mode.
class RetryPolicy {
  static const baseDelay = Duration(milliseconds: 250);
  static const maxRetryAfter = Duration(seconds: 10);
  static const retryableStatusCodes = {408, 429, 502, 503, 504};

  final int maxAttempts;
  final Duration silenceLimit;
  final bool triggerOfflineHook;

  const RetryPolicy({
    this.maxAttempts = 3,
    this.silenceLimit = const Duration(seconds: 10),
    this.triggerOfflineHook = true,
  }) : assert(maxAttempts >= 1, 'maxAttempts must be >= 1');

  /// Default for idempotent GETs: 3 attempts, fires the offline hook on
  /// transport exhaustion.
  static const RetryPolicy standard = RetryPolicy();

  /// Single-attempt policy for non-idempotent mutations (PUT/POST default)
  /// and for health-probe one-shots. Still fires the offline hook unless
  /// explicitly opted out (see `healthCheck`).
  static const RetryPolicy noRetry = RetryPolicy(maxAttempts: 1);

  /// [rules] for a request whose failure must not take the app offline.
  RetryPolicy.withoutOfflineHook(RetryPolicy rules)
    : maxAttempts = rules.maxAttempts,
      silenceLimit = rules.silenceLimit,
      triggerOfflineHook = false;
}
