// The review actions' stored submission kinds: each action carries its own,
// so a new action cannot be added without one.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';

void main() {
  test('each review action carries the submission kind it is stored under',
      () {
    expect(
      ReviewActionKind.values.map((k) => k.submissionKind).toList(),
      ['upload_commit', 'upload_resolve_duplicate'],
    );
  });
}
