import 'dart:convert';

/// The `error` code of the server's one "database busy" answer (503).
const databaseBusyCode = 'database_busy';

class ApiException implements Exception {
  final int statusCode;

  /// The raw text of the answer, or why it could not be read. Never shown to
  /// a person.
  final String body;

  /// The wait the answer's `Retry-After` header asked for, kept by the client
  /// when it raises; null when the answer had none (unknown).
  final Duration? headerRetryAfter;

  /// The identity that the music server puts on each of its answers. Null when
  /// the answer had none: it can be from something else, such as a proxy while
  /// the server restarts.
  final String? servedBy;

  ApiException(
    this.statusCode,
    this.body, {
    this.headerRetryAfter,
    this.servedBy,
  });

  late final Object? _detail = _parseDetail();

  Object? _parseDetail() {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map ? decoded['detail'] : null;
    } catch (_) {
      return null;
    }
  }

  String? get errorCode {
    final value = details?['error'];
    return value is String ? value : null;
  }

  bool? get retryable {
    final value = details?['retryable'];
    return value is bool ? value : null;
  }

  /// A 4xx that refuses the request itself: not a missing sign-in (401), a
  /// timeout (408) or a rate limit (429).
  bool get isRefusal =>
      statusCode >= 400 &&
      statusCode < 500 &&
      !const {401, 408, 429}.contains(statusCode);

  /// A refusal the server will answer the same way again: not one it calls
  /// retryable.
  bool get isDefinitiveRefusal => isRefusal && retryable != true;

  /// The code the answer is kept by: [errorCode], else its status.
  String get codeOrStatus => errorCode ?? 'http_$statusCode';

  /// Whether the server may have done the work all the same: a 5xx that is not
  /// its own answer, such as one of a proxy that got none from it.
  bool get leavesOutcomeOpen => servedBy == null && statusCode >= 500;

  /// Whether the music server itself said that it does not have what was asked
  /// for.
  bool get isGoneOnServer =>
      servedBy != null && (statusCode == 404 || statusCode == 410);

  /// How long the server asked to wait: the body's `retry_after_s` (a
  /// positive whole number of seconds), else the header wait the client kept
  /// when that is positive; null when neither is present or positive
  /// (unknown: a zero or past wait is no wait, the caller paces itself).
  Duration? get retryAfter {
    final seconds = details?['retry_after_s'];
    if (seconds is int && seconds > 0) return Duration(seconds: seconds);
    final h = headerRetryAfter;
    return h != null && h > Duration.zero ? h : null;
  }

  Map<String, dynamic>? get details {
    final detail = _detail;
    return detail is Map<String, dynamic> ? detail : null;
  }

  /// The sentence for a person in the answer's body; null when it has none.
  /// Never the error code, which a person must not read.
  String? get serverSentence {
    for (final key in const ['message', 'msg']) {
      final value = details?[key];
      if (value is String && value.trim().isNotEmpty) return value;
    }
    return null;
  }

  /// [serverSentence] of an answer the server calls final (`retryable: false`);
  /// null for a retryable one and one that does not say (unknown is not final).
  String? get finalRefusalMessage => retryable == false ? serverSentence : null;

  /// FastAPI field-validation errors, parsed through the shared envelope.
  List<dynamic>? get validationErrors => _detail is List ? _detail : null;

  /// Whether the server gave its reason as one plain sentence.
  bool get hasStringDetail => _detail is String;

  String? get detailMessage {
    final detail = _detail;
    if (detail is String && detail.isNotEmpty) return detail;
    if (detail is List) {
      final messages = [
        for (final item in detail)
          if (item is Map && item['msg'] is String) item['msg'] as String,
      ];
      if (messages.isNotEmpty) return messages.join('; ');
    }
    return serverSentence ?? errorCode;
  }

  @override
  String toString() => 'ApiException($statusCode): $body';
}

/// A 401 answer: a wait for sign-in, never a refusal or a failure.
bool isUnauthorized(Object cause) =>
    cause is ApiException && cause.statusCode == 401;

/// A 2xx answer whose body the client cannot read: no JSON, such as a web
/// page, or JSON that is no object.
class MalformedBodyException extends ApiException {
  MalformedBodyException(int statusCode, String reason)
    : super(statusCode, 'Malformed JSON response: $reason');

  /// The server said it succeeded.
  @override
  bool get leavesOutcomeOpen => true;
}

/// Thrown when the retry helper exhausts attempts on a transport-level error
/// (socket dropped, DNS failure, timeout, low-level http.ClientException).
///
/// Distinct from [ApiException] so callers can distinguish "backend
/// unreachable" from "backend returned an error response".
class NetworkException implements Exception {
  final String message;
  final Object? cause;
  final int attemptsMade;

  NetworkException(this.message, {this.cause, required this.attemptsMade});

  @override
  String toString() => 'NetworkException($attemptsMade attempts): $message';
}
