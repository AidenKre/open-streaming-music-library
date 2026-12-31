// An answer to the list of conversions that has no list.
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/conversion_jobs_harness.dart';

void main() {
  testWidgets('a running conversion stays in the list when an empty OK answers '
      'the question about it', (tester) async {
    final h = jobsHarness();
    h.server.answersEmptyOk = true;

    await h.enqueue();
    await tester.pump();

    expect(h.server.getRequests, isNotEmpty);
    expect(h.jobs.map((job) => job.jobId), [1]);
    h.close();
  });
}
