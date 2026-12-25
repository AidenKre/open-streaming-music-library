import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/services/activity/conversion_activity.dart';

import '../../helpers/activity_fakes.dart';

const _failed = ConversionFailed(message: 'no');

ActivityItem _active(String title) => ActivityItem(
  id: 'conversion:active',
  kind: ActivityKind.conversion,
  severity: ActivitySeverity.info,
  title: title,
  destination: const OpenConversions(),
  endedTitle: 'Conversions ended',
  isWork: true,
);

ActivityItem _failures(String title, {required int count}) => ActivityItem(
  id: 'conversion:failed',
  kind: ActivityKind.conversion,
  severity: ActivitySeverity.error,
  title: title,
  destination: const OpenConversions(),
  endedTitle: 'No failed conversions left',
  isWork: false,
  problemCount: count,
);

void _conversionTests() {
  group('conversion items', () {
    test('one for the jobs under way, one for the failed, with unknown '
        'progress', () {
      final fakes = ActivityFakes();
      final container = fakes.container();
      container.listen(conversionActivityProvider, (_, _) {});
      expect(container.read(conversionActivityProvider), isEmpty);

      fakes.conversions.put([
        conversionJob(1, _failed),
        conversionJob(2, const ConversionQueued()),
        conversionJob(3, const ConversionRunning()),
        conversionJob(4, const ConversionRunning()),
      ]);
      final items = container.read(conversionActivityProvider);
      expect(items, [
        _active('Converting 3 tracks'),
        _failures('1 conversion failed', count: 1),
      ]);
      expect([for (final item in items) item.progress], [null, null]);

      fakes.conversions.put([
        conversionJob(1, _failed),
        conversionJob(2, _failed),
        conversionJob(3, const ConversionRunning()),
      ]);
      expect(container.read(conversionActivityProvider), [
        _active('Converting 1 track'),
        _failures('2 conversions failed', count: 2),
      ]);
    });

    test('done and cancelled jobs have no item', () {
      final fakes = ActivityFakes();
      final container = fakes.container();
      container.listen(conversionActivityProvider, (_, _) {});
      expect(container.read(conversionActivityProvider), isEmpty);
      fakes.conversions.put([conversionJob(1, const ConversionQueued())]);
      expect(container.read(conversionActivityProvider), hasLength(1));
      fakes.conversions.put([
        conversionJob(1, const ConversionDone()),
        conversionJob(2, const ConversionCancelled()),
      ]);
      expect(container.read(conversionActivityProvider), isEmpty);
    });
  });
}

void main() {
  _conversionTests();
}
