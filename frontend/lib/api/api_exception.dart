import 'dart:convert';

/// The `error` code of the server's one "database busy" answer (503).
const databaseBusyCode = 'database_busy';

class ApiException implements Exception {
  final int statusCode;
  final String message;

  /// The wait the answer's `Retry-After` header asked for, kept by the client
  /// when it raises; null when the answer had none (unknown).
  final Duration? headerRetryAfter;

  /// The identity that the music server puts on each of its answers. Null when
  /// the answer had none: it can be from something else, such as a proxy while
  /// the server restarts.
  final String? servedBy;

  ApiException(
    this.statusCode,
    this.message, {
    this.headerRetryAfter,
    this.servedBy,
  });

  late final Object? _detail = _parseDetail();

  Object? _parseDetail() {
    try {
      final body = jsonDecode(message);
      return body is Map ? body['detail'] : null;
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

  /// A 4xx the server will answer the same way again (not auth, timeout,
  /// rate limit, or an explicitly retryable answer).
  bool get isDefinitiveRefusal =>
      statusCode >= 400 &&
      statusCode < 500 &&
      statusCode != 401 &&
      statusCode != 408 &&
      statusCode != 429 &&
      retryable != true;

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

  /// Whether the reason for this answer passes without anyone doing something:
  /// a wait that it names, or a busy server or a proxy that could not reach it.
  /// A 500 is a fault that the same request meets again.
  bool get passesByItself =>
      retryAfter != null ||
      (retryable != false && const {502, 503, 504}.contains(statusCode));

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
  String toString() => 'ApiException($statusCode): $message';
}

/// A 2xx answer whose body is not JSON at all, such as a web page.
class MalformedBodyException extends ApiException {
  MalformedBodyException(int statusCode, String reason)
    : super(statusCode, 'Malformed JSON response: $reason');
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
