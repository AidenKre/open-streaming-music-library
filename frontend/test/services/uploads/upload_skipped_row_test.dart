// The row of a file that the server had already.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/upload_intent_record.dart';

UploadRow _duplicate({String? runId, String? transferOperationUuid}) =>
    UploadsOverview.of(availability: .available).rowFor(
      intentRecord(
        'a',
        state: 'duplicate',
        runId: runId,
        transferOperationUuid: transferOperationUuid,
        expectedLength: 26000000,
      ),
    );

void main() {
  test('one that was never sent says so in place of its size', () {
    final row = _duplicate(runId: 'r1');
    expect(row.statusText, 'Already on the server');
    expect(row.detailText, 'not uploaded again');
    expect(row.sizeText, isNull);
  });

  test('one that was sent, or added elsewhere, does not say that', () {
    for (final row in [
      _duplicate(runId: 'r1', transferOperationUuid: 'sent'),
      _duplicate(),
    ]) {
      expect(row.statusText, 'Not imported: a duplicate');
      expect(row.detailText, isNull);
      expect(row.sizeText, '26 MB');
    }
  });
}
