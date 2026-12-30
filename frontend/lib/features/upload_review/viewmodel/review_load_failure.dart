import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/gated_send.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/upload_review_text.dart';
import 'package:frontend/services/library_tools_pages.dart';
import 'package:frontend/services/session_service.dart';

/// Why the files of a review could not be read.
class ReviewLoadFailure {
  ReviewLoadFailure.of(Object error)
    : this._(
        refusal: switch (error) {
          BindingNotVerified(:final reason) => reason,
          TokenWithheldException() ||
          NetworkException() => BindingRefusal.notYet,
          _ => null,
        },
        sentence: switch (error) {
          ApiException(isDefinitiveRefusal: true, :final serverSentence) =>
            serverSentence,
          ApiException(:final finalRefusalMessage) => finalRefusalMessage,
          _ => null,
        },
        isFinal:
            error is ApiException &&
            (error.isDefinitiveRefusal || error.retryable == false),
      );

  const ReviewLoadFailure._({
    required this.refusal,
    required this.sentence,
    required this.isFinal,
  });

  /// Why the server could not be reached; null when it was.
  final BindingRefusal? refusal;

  /// What the server says of an answer that stays the same.
  final String? sentence;
  final bool isFinal;

  /// Once a block of the server has ended, [refusal] no longer says why.
  ReviewLoadFailure afterBlock() =>
      ReviewLoadFailure._(refusal: null, sentence: sentence, isFinal: isFinal);

  ErrorStatus statusFor(ServerBlockedReason blocked) {
    final isReachable = refusal == null && blocked == ServerBlockedReason.none;
    return ErrorStatus(
      message: reviewLoadFailedText(
        isReachable
            ? null
            : libraryToolsUnreachable(blocked: blocked, refusal: refusal),
        refusal: sentence,
      ),
      canRetry: !isFinal && libraryToolsRetryHelps(blocked),
    );
  }
}
