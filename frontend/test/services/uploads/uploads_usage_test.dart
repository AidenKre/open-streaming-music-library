// The usage figures: read on demand, when a batch ends, and at most every
// usageRefreshInterval while an item is in progress; the last figures stay
// while a read cannot be made. "Read when Uploads opens" is the page
// controller's call of refresh().
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/test_container.dart';
import '../../helpers/upload_groups.dart';

class _FakeManager implements UploadManager {
  final batchesNotifier = ValueNotifier<Map<String, UploadBatch>>(const {});
  @override
  ValueListenable<Map<String, UploadBatch>> get batches => batchesNotifier;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

UploadBatch _batch(String id, Map<String, int> counts) => UploadBatch(
  batchUuid: id,
  label: null,
  createdAt: 1,
  updatedAt: 1,
  itemCount: counts.values.fold(0, (a, b) => a + b),
  stateCounts: counts,
);

UploadUsage _usage(int libraryBytes) => UploadUsage(
  libraryBytes: libraryBytes,
  librarySizesUnknown: 0,
  waitingBytes: 0,
  waitingToCheck: 0,
  limit: const SizeLimitNone(),
);

late FakeUploadsApi api;
late _FakeManager _manager;
late StreamController<Map<UploadGroup, int>> counts;
late ProviderContainer container;
int reads = 0;

void show(bool isShown) =>
    container.read(uploadsVisibilityProvider).setVisible(isShown);

/// A scope whose Uploads page is shown.
ProviderContainer make({bool disposeAtEnd = true}) {
  final made = testContainer(
    overrides: [
      uploadsApiProvider.overrideWithValue(api),
      uploadManagerProvider.overrideWithValue(_manager),
      uploadStateCountsProvider.overrideWith((ref) => counts.stream),
    ],
    disposeAtEnd: disposeAtEnd,
  );
  made.read(uploadsVisibilityProvider).setVisible(true);
  return made;
}

void _fakes() {
  reads = 0;
  api = FakeUploadsApi()
    ..onUsage = () async {
      reads++;
      return _usage(reads);
    };
  _manager = _FakeManager();
  counts = StreamController<Map<UploadGroup, int>>.broadcast();
  // Teardowns run last-registered first: a test's container and its
  // subscription go before the stream and the notifier they listen to.
  addTearDown(_manager.batchesNotifier.dispose);
  addTearDown(counts.close);
}

void main() {
  _leftPageTests();
  setUp(_fakes);

  test('refresh reads the route and keeps the answer', () async {
    container = make();
    final sub = container.listen(uploadUsageProvider, (_, _) {});
    addTearDown(sub.close);
    expect(container.read(uploadUsageProvider), isNull);

    await container.read(uploadUsageProvider.notifier).refresh();

    expect(reads, 1);
    expect(container.read(uploadUsageProvider)?.libraryBytes, 1);
  });

  testWidgets('a batch of this device that ends is read once; others are not', (
    tester,
  ) async {
    container = make();
    final sub = container.listen(uploadUsageProvider, (_, _) {});
    addTearDown(sub.close);
    await tester.pump();

    _manager.batchesNotifier.value = {
      'b1': _batch('b1', {'receiving': 1}),
      'old': _batch('old', {'imported': 4}),
    };
    await tester.pump();
    expect(reads, 0, reason: 'a batch still sending, an old one finished');

    _manager.batchesNotifier.value = {
      'b1': _batch('b1', {'receiving': 1, 'validating': 1}),
      'old': _batch('old', {'imported': 4}),
    };
    await tester.pump();
    expect(reads, 0, reason: 'still in progress');

    _manager.batchesNotifier.value = {
      'b1': _batch('b1', {'imported': 2}),
      'old': _batch('old', {'imported': 4}),
    };
    await tester.pump();
    expect(reads, 1);
    expect(container.read(uploadUsageProvider)?.libraryBytes, 1);
  });

  testWidgets(
    'while an item is in progress it reads every interval, else never',
    (tester) async {
      container = make();
      final sub = container.listen(uploadUsageProvider, (_, _) {});
      addTearDown(sub.close);
      await tester.pump();

      await tester.pump(usageRefreshInterval * 3);
      expect(reads, 0, reason: 'nothing in progress');

      counts.add(groupsByState({.receiving: 1}));
      await tester.pump();
      await tester.pump(usageRefreshInterval - const Duration(seconds: 1));
      expect(reads, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(reads, 1);
      await tester.pump(usageRefreshInterval * 2);
      expect(reads, 3);

      counts.add(groupsByState({.imported: 1}));
      await tester.pump();
      await tester.pump(usageRefreshInterval * 4);
      expect(
        reads,
        4,
        reason:
            'one read when the last local work ended, then the timer is '
            'cancelled when nothing runs',
      );
    },
  );

  testWidgets('disposing the provider stops the timer', (tester) async {
    container = make(disposeAtEnd: false);
    final sub = container.listen(uploadUsageProvider, (_, _) {});
    counts.add(groupsByState({.transferring: 2}));
    await tester.pump();
    await tester.pump(usageRefreshInterval);
    expect(reads, 1);

    sub.close();
    container.dispose();
    await tester.pump(usageRefreshInterval * 3);
    expect(reads, 1);
  });

  test('a read that cannot be made leaves the last figures', () async {
    container = make();
    final sub = container.listen(uploadUsageProvider, (_, _) {});
    addTearDown(sub.close);
    final notifier = container.read(uploadUsageProvider.notifier);
    await notifier.refresh();
    expect(container.read(uploadUsageProvider)?.libraryBytes, 1);

    api.onUsage = () async => throw const TokenWithheldException();
    await notifier.refresh();
    expect(container.read(uploadUsageProvider)?.libraryBytes, 1);

    api.onUsage = () async => throw apiError(503, 'database_busy');
    await notifier.refresh();
    expect(container.read(uploadUsageProvider)?.libraryBytes, 1);
  });
}

void _leftPageTests() {
  group('a page that was left', () {
    setUp(_fakes);

    testWidgets(
      'a page that was left asks for no figures, also when the upload '
      'ends, until it is shown again',
      (tester) async {
        container = make();
        final sub = container.listen(uploadUsageProvider, (_, _) {});
        addTearDown(sub.close);
        _manager.batchesNotifier.value = {
          'b1': _batch('b1', {'receiving': 1}),
        };
        counts.add(groupsByState({.transferring: 1}));
        await tester.pump();

        show(false);
        await tester.pump(usageRefreshInterval * 3);
        _manager.batchesNotifier.value = {
          'b1': _batch('b1', {'imported': 1}),
        };
        counts.add(groupsByState({.imported: 1}));
        await tester.pump();
        await tester.pump(usageRefreshInterval * 3);
        expect(reads, 0);

        counts.add(groupsByState({.transferring: 1}));
        await tester.pump();
        show(true);
        await tester.pump(usageRefreshInterval);
        expect(reads, 1);
        show(false);
      },
    );
  });
}
