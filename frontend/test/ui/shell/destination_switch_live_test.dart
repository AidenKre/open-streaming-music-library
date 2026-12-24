import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/feed/feed.dart';
import 'package:frontend/ui/feed/feed_header.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';

import '../../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../fake_session_controls.dart';
import 'destination_switch_harness.dart' show pageOf;

late BrowseHarness _h;

void main() {
  // Real I/O: outside the tests' fake clock.
  setUp(() async {
    final db = testDatabase(closeAtEnd: false);
    await seedLibrary(db, const [
      SeedTrack(
        uuid: 'u1',
        title: 'Song',
        artistId: 4,
        artist: 'Ann',
        albumId: 9,
        album: 'Air',
        downloaded: true,
      ),
    ]);
    _h = await BrowseHarness.create(db);
  });
  tearDown(() async {
    await _h.db.close();
    await _h.dispose();
  });
  _pushedSearch();
}

/// A tab navigator under the shell's insets and the session host; [open] runs
/// with its context once it is pumped.
Future<void> _pumpAndOpen(
  WidgetTester tester,
  Widget Function(Widget home) wrap,
  void Function(BuildContext context, WidgetRef ref) open,
) async {
  late BuildContext context;
  late WidgetRef ref;
  final tab = Navigator(
    onGenerateRoute: (_) => MaterialPageRoute<void>(
      builder: (_) => Consumer(
        builder: (c, r, _) {
          context = c;
          ref = r;
          return const Scaffold();
        },
      ),
    ),
  );
  await tester.pumpWidget(
    wrap(SessionHost(root: ShellChromeInsets(top: 90, bottom: 40, child: tab))),
  );
  await tester.pump();
  open(context, ref);
  await tester.pumpAndSettle();
}

void _pushedSearch() {
  group('pushed search page', () {
    testWidgets('sits directly under its back bar inside the shell', (
      tester,
    ) async {
      await _pumpAndOpen(
        tester,
        (home) => _h.wrap(
          home,
          overrides: [
            sessionControlsProvider.overrideWithValue(FakeSessionControls()),
          ],
        ),
        (context, _) => Navigator.of(context)
            .push(
              MaterialPageRoute<void>(
                builder: (_) => pageOf(
                  const OpenSeeAll(SearchSeeAll(MediaKind.artists, query: 'a')),
                ),
              ),
            )
            .ignore(),
      );
      expect(
        tester.getTopLeft(find.byType(FeedHeader)).dy,
        tester.getBottomLeft(find.byType(AppBar)).dy,
      );
      expect(
        tester
            .widget<SectionedFeedView>(find.byType(SectionedFeedView))
            .bottomPadding,
        40,
      );
      await teardownTree(tester);
    });
  });
}
