import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/ui/downloaded_tracks_page.dart';

import '../helpers/test_database.dart';
import 'browse_harness.dart';

/// The Downloaded page's header: how many tracks are on the device and
/// their size (one track reads "1 track", never "1 tracks").
void main() {
  late AppDatabase db;
  late BrowseHarness harness;

  setUp(() async {
    db = testDatabase(closeAtEnd: false);
    harness = await BrowseHarness.create(db);
  });

  tearDown(() async {
    await harness.dispose();
    await db.close();
  });

  Future<void> pumpWith(
    WidgetTester tester, {
    required int count,
    required int? bytes,
  }) async {
    await tester.pumpWidget(
      harness.wrap(
        const DownloadedTracksPage(),
        overrides: [
          downloadedStatsProvider.overrideWith(
            (ref) => Stream.value(
              DownloadsUsage(trackCount: count, bytes: bytes, quality: null),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
  }

  // 4.2 MB: 4.2 * 1024 * 1024 bytes, rounded.
  const fourPointTwoMb = 4404019;

  for (final (count, bytes, expected) in [
    (1, fourPointTwoMb, '1 track • 4.2 MB'),
    (1, null, '1 track'),
    (3, fourPointTwoMb, '3 tracks • 4.2 MB'),
    (3, null, '3 tracks'),
  ]) {
    testWidgets('$count downloaded, $bytes bytes: "$expected"', (tester) async {
      await pumpWith(tester, count: count, bytes: bytes);
      expect(find.text(expected), findsOneWidget);
      await teardownTree(tester);
    });
  }

  testWidgets('nothing downloaded: no header', (tester) async {
    await pumpWith(tester, count: 0, bytes: 0);
    expect(find.textContaining(RegExp(r'^\d+ tracks?\b')), findsNothing);
    await teardownTree(tester);
  });
}
