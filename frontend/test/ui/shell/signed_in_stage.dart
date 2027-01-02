import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/browse_controller.dart';
import 'package:frontend/ui/home/home_suggestions_controller.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/counting_browse.dart';
import '../../helpers/fake_session_service.dart';
import '../../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_credentials.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../fake_home_suggestions_controls.dart';
import '../fake_session_controls.dart';
import 'app_frame_stage.dart' show setWindow;

/// The sizes of a phone and of a desktop window.
const phoneWindow = Size(390, 844);
const desktopWindow = Size(1280, 800);

/// The signed-in app over a library of its own, with a server that takes
/// uploads and answers nothing. Made once for a group of tests: each begins
/// with a new library and new fakes.
///
/// Two songs are in the library: 'Kept Song' (d1) on 'Kept Album' (10) of
/// 'Downloaded Artist' (1), which is on the device, and 'Remote Song' (s1) on
/// 'Remote Album' (20) of 'Streaming Artist' (2).
class SignedInStage {
  SignedInStage() {
    setUpAll(loadAppFonts);
    // Real I/O: outside the tests' fake clock.
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      _db = testDatabase(closeAtEnd: false);
      await seedLibrary(_db, _songs);
      harness = await BrowseHarness.create(_db);
      _wasShown = false;
      session = FakeSessionControls();
      service = FakeSessionService(
        start: const SessionStart(SessionStartKind.online),
      );
      browse = CountingBrowse();
      suggestions = FakeHomeSuggestionsControls();
    });
    tearDown(() async {
      await _db.close();
      await harness.dispose();
    });
  }

  static const _songs = [
    SeedTrack(
      uuid: 'd1',
      title: 'Kept Song',
      artistId: 1,
      artist: 'Downloaded Artist',
      albumId: 10,
      album: 'Kept Album',
      downloaded: true,
    ),
    SeedTrack(
      uuid: 's1',
      title: 'Remote Song',
      artistId: 2,
      artist: 'Streaming Artist',
      albumId: 20,
      album: 'Remote Album',
    ),
  ];

  static const _takesUploads = AppInfo(
    features: FeatureBlocks(uploads: UploadsFeature(version: 1)),
  );

  late AppDatabase _db;
  late BrowseHarness harness;
  late bool _wasShown;
  late FakeSessionControls session;

  /// The session behind [signInGate].
  late FakeSessionService service;
  late CountingBrowse browse;
  late FakeHomeSuggestionsControls suggestions;

  /// Twelve songs that all have 'Zed' in their names, each on its own album.
  Future<void> addZedSongs() => seedLibrary(_db, [
    for (var i = 1; i <= 12; i++)
      SeedTrack(
        uuid: 'z$i',
        title: 'Zed Song $i',
        artistId: 100 + i,
        artist: 'Zed Artist $i',
        albumId: 100 + i,
        album: 'Zed Album $i',
      ),
  ]);

  /// 'Long Album' (30) of 'Long Artist' (3), higher than any window.
  Future<void> addLongAlbum() => seedLibrary(_db, [
    for (var i = 1; i <= 40; i++)
      SeedTrack(
        uuid: 'l$i',
        title: 'Long Song $i',
        artistId: 3,
        artist: 'Long Artist',
        albumId: 30,
        album: 'Long Album',
        trackNumber: i,
      ),
  ]);

  /// Shows the [app] in a window of [size], and draws until nothing changes any
  /// more. Once the app is out of the tree it can be shown again, with a new
  /// [harness] over the same library.
  Future<void> show(
    WidgetTester tester, {
    Size size = phoneWindow,
    EdgeInsets safeArea = EdgeInsets.zero,
    Widget? home,
    AppInfo appInfo = _takesUploads,
    List<Override> overrides = const [],
  }) async {
    if (_wasShown && find.byType(SessionHost).evaluate().isEmpty) {
      await tester.runAsync(_renewHarness);
    }
    _wasShown = true;
    setWindow(tester, size, safeArea: safeArea);
    await tester.pumpWidget(
      app(home: home, appInfo: appInfo, overrides: overrides),
    );
    await tester.pumpAndSettle();
  }

  /// A player notifier belongs to one provider scope for good.
  Future<void> _renewHarness() async {
    await harness.dispose();
    harness = await BrowseHarness.create(_db);
  }

  /// The whole app, or [home] in its place.
  Widget app({
    Widget? home,
    AppInfo appInfo = _takesUploads,
    List<Override> overrides = const [],
  }) => harness.wrap(
    home ?? signedInApp(),
    appInfo: appInfo,
    overrides: [
      apiClientProvider.overrideWithValue(
        testApiClient(
          '',
          MockClient((_) async => throw Exception('no answer')),
        ),
      ),
      credentialStoreTestOverride(),
      session.asOverride,
      sessionServiceProvider.overrideWithValue(service),
      browseControlsProvider.overrideWithValue(browse),
      homeSuggestionsControlsProvider.overrideWithValue(suggestions),
      ...overrides,
    ],
  );

  /// Makes 'Kept Song' the current track.
  Future<void> play(WidgetTester tester) async {
    harness.audio.showTrack(await song(tester, 'd1'));
    await tester.pumpAndSettle();
  }

  Future<TrackUI> song(WidgetTester tester, String uuid) async =>
      (await tester.runAsync(() => BrowseRepository(_db).getTrack(uuid)))!;
}

/// Opens a page with an `AppBar` of its own, that of the tracks, on the shown
/// tab.
const oldPageOnTab = OpenGetInfo(TracksScope([]));

/// Draws what has changed, and the end of the motion to it, also on a page
/// that never stops moving.
Future<void> drawMotion(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  // The frame's bar comes back once the page that slid out is gone.
  await tester.pump();
}

/// The providers of the signed-in app.
ProviderContainer scopeOf(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(SessionHost)),
  listen: false,
);

NavigationCommands navigationOf(WidgetTester tester) =>
    scopeOf(tester).read(navigationCommandsProvider);

NavigationState navigationStateOf(WidgetTester tester) =>
    scopeOf(tester).read(navigationProvider);

EffectsCommands effectsOf(WidgetTester tester) =>
    scopeOf(tester).read(effectsCommandsProvider);

/// Types [query] into the field of the Search tab, and waits for the results.
Future<void> typeSearch(WidgetTester tester, String query) async {
  await tester.enterText(
    find.descendant(
      of: find.byType(SearchPage),
      matching: find.byType(TextField),
    ),
    query,
  );
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
}
