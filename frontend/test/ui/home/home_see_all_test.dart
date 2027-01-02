// The Home rail header's "See all" opens the page of what was played with
// Home's current chip value; it is offered only when the rail has content to
// see (Ready) or was emptied by the chip (filtered empty).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/recently_played/recently_played.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/ui/feed/feed.dart';
import 'package:frontend/ui/home/home_controller.dart';
import 'package:frontend/ui/home/home_page.dart';

import '../../features/recently_played/fake_recently_played_commands.dart';
import '../../features/recently_played/view/recently_played_stage.dart'
    show withoutRows;
import '../../helpers/fake_home_controls.dart' show FakeHomeControls;
import '../../helpers/test_database.dart';
import '../browse_harness.dart';

TrackUI _track(String uuid) => TrackUI(
  uuidId: uuid,
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  title: 'Song $uuid',
  artist: 'Ann',
  duration: 1,
  bitrateKbps: null,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

final _seeAll = find.widgetWithText(TextButton, 'See all');

void main() {
  late AppDatabase db;
  late BrowseHarness harness;
  late List<bool> opened;
  late List<bool> closed;
  late FakeRecentlyPlayedCommands played;

  setUp(() async {
    db = testDatabase(closeAtEnd: false);
    harness = await BrowseHarness.create(db);
    opened = [];
    closed = [];
    played = FakeRecentlyPlayedCommands();
  });
  tearDown(() async {
    await harness.dispose();
    await db.close();
  });

  /// Notes each new view model of [place], which has read that there is
  /// nothing, so that the page is at rest.
  List<Override> playedFrom(RecentlyPlayedOverview place) => [
    recentlyPlayedStateProvider(place).overrideWithBuild((ref, _) {
      opened.add(place.downloadedOnly);
      ref.onDispose(() => closed.add(place.downloadedOnly));
      return withoutRows(
        place,
        const EmptyStatus(message: noRecentlyPlayedMessage),
        isDownloadedOnly: place.downloadedOnly,
      );
    }),
    recentlyPlayedCommandsProvider(place).overrideWithValue(played),
  ];

  Future<void> pumpHome(WidgetTester tester, FakeHomeControls fake) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      harness.wrapSignedIn(
        const HomePage(),
        overrides: [
          homeControlsProvider.overrideWithValue(fake),
          for (final isOn in [true, false])
            ...playedFrom(RecentlyPlayedOverview(downloadedOnly: isOn)),
        ],
      ),
    );
    await tester.pump();
  }

  testWidgets('offered in Ready and filtered empty only', (tester) async {
    final fake = FakeHomeControls(const HomeRecentsLoading());
    await pumpHome(tester, fake);
    expect(_seeAll, findsNothing, reason: 'loading');
    fake.recentsState = const HomeRecentsFailed();
    await tester.pump();
    expect(_seeAll, findsNothing, reason: 'error');
    fake.recentsState = const HomeRecentsEmpty(filtered: false);
    await tester.pump();
    expect(_seeAll, findsNothing, reason: 'no history at all');
    fake.recentsState = const HomeRecentsEmpty(filtered: true);
    await tester.pump();
    expect(_seeAll, findsOneWidget, reason: 'filtered empty');
    fake.recentsState = HomeRecentsReady([TrackEntity(_track('a'))]);
    await tester.pump();
    expect(_seeAll, findsOneWidget, reason: 'ready');
    await teardownTree(tester);
  });

  testWidgets('sits in the rail title row', (tester) async {
    final fake = FakeHomeControls(HomeRecentsReady([TrackEntity(_track('a'))]));
    await pumpHome(tester, fake);
    final title = tester.getRect(find.text('Recently played'));
    final action = tester.getRect(_seeAll);
    expect(action.left, greaterThan(title.right));
    expect(action.center.dy, closeTo(title.center.dy, 12));
    await teardownTree(tester);
  });

  testWidgets("opens the page of what was played with Home's current chip "
      'value, and reads anew when it is opened again', (tester) async {
    final fake = FakeHomeControls(HomeRecentsReady([TrackEntity(_track('a'))]));
    await pumpHome(tester, fake);
    fake.setDownloaded(true);
    await tester.pump();
    await tester.tap(_seeAll);
    await tester.pumpAndSettle();
    expect(opened, [true]);
    expect(
      tester.widget<RecentlyPlayedPage>(find.byType(RecentlyPlayedPage)).place,
      const RecentlyPlayedOverview(downloadedOnly: true),
    );

    // The chip of the page is its own: a press leaves Home's alone.
    await tester.tap(find.bySemanticsLabel('Downloaded').hitTestable().first);
    expect(played.calls, ['downloaded']);
    expect(fake.filters.downloaded, isTrue);

    await tester.tap(find.bySemanticsLabel('Back').hitTestable().first);
    await tester.pumpAndSettle();
    expect(find.byType(RecentlyPlayedPage), findsNothing);
    // What nobody watches any more is disposed by a timer after the last frame.
    await tester.pump(const Duration(milliseconds: 1));
    expect(closed, [true]);

    fake.setDownloaded(false);
    await tester.pump();
    await tester.tap(_seeAll);
    await tester.pumpAndSettle();
    expect(opened, [true, false]);
    await teardownTree(tester);
  });
}
