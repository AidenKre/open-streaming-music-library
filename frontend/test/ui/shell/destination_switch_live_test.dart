import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/ui/conversion_controller.dart';
import 'package:frontend/ui/feed/feed.dart';
import 'package:frontend/ui/feed/feed_header.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';

import '../../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../fake_conversion_controls.dart';
import '../fake_session_controls.dart';
import 'destination_switch_harness.dart' show pageOf;

const _appInfo = AppInfo(
  entities: {
    'track': EntityInfo(actions: ['convert']),
  },
  conversion: ConversionCapabilities(
    targets: [ConversionTargetInfo(codec: 'mp3', isLossless: false)],
  ),
);

final _song = TrackUI(
  uuidId: 'u1',
  title: 'Song',
  artist: 'Ann',
  codec: 'flac',
  createdAt: 0,
  lastUpdated: 0,
  duration: 180,
  bitrateKbps: 900,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

class _ActiveJob extends ConversionJobsNotifier {
  @override
  List<ConversionJob> build() => const [
    ConversionJob(
      jobId: 5,
      uuidId: 'u1',
      targetCodec: 'mp3',
      targetContainer: 'mp3',
      status: ConversionQueued(),
    ),
  ];
}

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
  _liveMenu();
  _conversionRows();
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

void _liveMenu() {
  group('item menu with counts not yet read', () {
    for (final scope in const <LibraryScope>[
      AlbumScope(artistId: 4, albumId: 9),
      ArtistScope(artistId: 4),
    ]) {
      testWidgets('shows what is downloaded: $scope', (tester) async {
        await _pumpAndOpen(
          tester,
          (home) => _h.wrap(
            home,
            offline: true,
            overrides: [
              sessionControlsProvider.overrideWithValue(FakeSessionControls()),
            ],
          ),
          (context, ref) => openDestination(
            context,
            ref,
            OpenItemMenu(LibraryItemSubject(scope), Rect.zero),
          ),
        );
        expect(find.text('Delete downloads'), findsOneWidget);
        expect(find.text('Download'), findsNothing);
        await tester.tap(find.text('Add to Queue'));
        await tester.pumpAndSettle();
        expect(_h.audio.calls.single['method'], 'addToQueue');
        await teardownTree(tester);
      });
    }
  });
}

/// Opens the menu on [_song] with a server that converts it.
Future<FakeConversionControls> _trackMenu(
  WidgetTester tester, {
  ConversionJobsNotifier Function()? jobs,
}) async {
  final conversions = FakeConversionControls();
  await _pumpAndOpen(
    tester,
    (home) => _h.wrap(
      // The harness already overrides the jobs: override them again below.
      jobs == null
          ? home
          : ProviderScope(
              overrides: [conversionJobsProvider.overrideWith(jobs)],
              child: home,
            ),
      appInfo: _appInfo,
      overrides: [
        sessionControlsProvider.overrideWithValue(FakeSessionControls()),
        conversionControlsProvider.overrideWithValue(conversions),
      ],
    ),
    (context, ref) => openDestination(
      context,
      ref,
      OpenItemMenu(LibraryItemSubject(TrackScope(_song)), Rect.zero),
    ),
  );
  return conversions;
}

void _conversionRows() {
  group('track item menu conversions', () {
    testWidgets('Convert starts the convert flow', (tester) async {
      final conversions = await _trackMenu(tester);
      await tester.tap(find.text('Convert…'));
      await tester.pumpAndSettle();
      expect(conversions.calls, ['begin u1 null null', 'end u1']);
      await teardownTree(tester);
    });

    testWidgets('an active job offers its cancel instead', (tester) async {
      final conversions = await _trackMenu(tester, jobs: _ActiveJob.new);
      expect(find.text('Convert…'), findsNothing);
      await tester.tap(find.text('Cancel conversion'));
      await tester.pumpAndSettle();
      expect(conversions.calls, ['cancel 5']);
      await teardownTree(tester);
    });
  });
}
