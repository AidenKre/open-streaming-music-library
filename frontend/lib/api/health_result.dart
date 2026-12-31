/// Result of a health check. `unreachable` means the network call itself
/// failed (transport-level) — eligible for offline mode. `serverError` means
/// the server answered with a non-2xx (e.g. 500) or an unexpected body — the
/// server is up but misbehaving, so the user should see an inline error
/// rather than enter offline mode. At app launch every answer that is not
/// OSML's healthy answer is treated like `unreachable` (see
/// `SessionService.resumeSavedSession`).
enum HealthStatus { ok, serverError, unreachable }

class HealthResult {
  final HealthStatus status;
  final String? message;

  /// The status of an `ApiException` answer: the HTTP status of a non-2xx
  /// answer, and the 2xx status of a body that is not valid JSON or not a
  /// JSON object. Null for a well-formed JSON object that is not OSML's, for
  /// an empty body, and for transport failures.
  final int? statusCode;

  /// The answer was 2xx and its body is no JSON object, such as a web page, or
  /// is empty (a bare `{}` counts as empty: the client cannot tell the two
  /// apart).
  final bool bodyNotJson;
  const HealthResult(
    this.status, [
    this.message,
    this.statusCode,
    this.bodyNotJson = false,
  ]);
  bool get isOk => status == HealthStatus.ok;
}
