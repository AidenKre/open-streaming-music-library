// The failure rules the upload manager and the deletion manager share for
// what they send through [DurableSubmission]. Model code: nothing from ui/.
import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/operations/durable_submission.dart';

/// The managers' rule for a refused review answer (upload commit, resolve
/// duplicate) and a refused deletion submission: every
/// [ApiException.isRefusal] is final, WHATEVER the server's `retryable` flag
/// says. Null for anything else (the caller's next rule, or the built-in
/// classification, decides).
///
/// It is not [ApiException.isDefinitiveRefusal] on purpose. That rule honours
/// `retryable`, and [DurableSubmission] applies it by itself, so the upload
/// allocation and the content transfer follow it (a busy slot or a full disk
/// may pass later). A review answer or a deletion is a frozen body the person
/// confirmed: the same body would be refused again, so the operation ends here
/// and the person decides again, under a new operation.
SubmissionFailureDisposition? refusalIsFinal(Object error) =>
    error is ApiException && error.isRefusal
    ? SubmissionTerminal(error.codeOrStatus)
    : null;

/// The code [refusalIsFinal] gives a request with a value the server does not
/// accept (a 422 without a code of the server's own).
const valuesRefusedCode = 'http_422';

/// A failed status query of a submission, so its failure hook can tell it
/// from a failed send: a failed status query never settles an operation as
/// refused.
class StatusQueryFailed implements Exception {
  const StatusQueryFailed(this.cause);
  final Object cause;
}
