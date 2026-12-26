import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/features/album/viewmodel/album_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/tab_navigators.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_credentials.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../design/buttons.dart' show buttonNamed;
import '../fake_session_controls.dart';
import 'destination_switch_harness.dart' show destinationRows;

late BrowseHarness _h;

void main() {
  // Real I/O: outside the tests' fake clock.
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final db = testDatabase(closeAtEnd: false);
    await seedLibrary(db, const [
      SeedTrack(
        uuid: 'u1',
        title: 'Song',
        artistId: 4,
        artist: 'Ann',
        albumId: 9,
        album: 'Air',
      ),
    ]);
    _h = await BrowseHarness.create(db);
  });
  tearDown(() async {
    await _h.db.close();
    await _h.dispose();
  });

  _everyPageTest();
  _aboveFrameTest();
  _goneTests();
}

/// The tabs with the pages of the app, over a library with the album Air (9)
/// of Ann (4) and a server that does not answer.
class _App {
  _App(this._tester);

  final WidgetTester _tester;

  late final _container = ProviderScope.containerOf(
    _tester.element(find.byType(TabNavigators)),
    listen: false,
  );

  NavigationCommands get commands =>
      _container.read(navigationCommandsProvider);

  NavigationState get state => _container.read(navigationProvider);

  static Future<_App> show(WidgetTester tester) async {
    await tester.pumpWidget(
      _h.wrap(
        signedInApp(
          root: TabNavigators(rootOf: (tab) => Text('root of ${tab.name}')),
        ),
        overrides: [
          apiClientProvider.overrideWithValue(
            testApiClient(
              '',
              MockClient((_) async => throw Exception('no answer')),
            ),
          ),
          credentialStoreTestOverride(),
          sessionControlsProvider.overrideWithValue(FakeSessionControls()),
        ],
      ),
    );
    return _App(tester);
  }

  /// Draws what has changed, and the end of the motion to it. Pages that load
  /// for ever never settle.
  Future<void> draw() async {
    await _tester.pump();
    await _tester.pump(const Duration(seconds: 1));
  }

  Future<void> openThroughQueue(Destination destination) {
    _container.read(effectsCommandsProvider).open(destination);
    return draw();
  }

  Future<void> selectTab(ShellTab tab) {
    commands.selectTab(tab);
    return draw();
  }
}

void _everyPageTest() {
  testWidgets('every page of a tab from the effects queue is open, on '
      'screen, and still there after a tab switch and back', (tester) async {
    final app = await _App.show(tester);
    for (final (:destination, :page, :tab, :above, takesPlace: _)
        in destinationRows) {
      if (page == null || above) continue;
      final owner = tab ?? ShellTab.home;
      final reason = '${destination.runtimeType} with $page';

      await app.openThroughQueue(destination);
      expect(app.state.tab, owner, reason: reason);
      expect(app.state.pages, [destination], reason: reason);
      expect(find.byType(page), findsOneWidget, reason: reason);

      await app.selectTab(ShellTab.search);
      expect(find.text('root of search'), findsOneWidget, reason: reason);
      expect(
        find.byType(page, skipOffstage: false),
        findsNothing,
        reason: reason,
      );

      await app.selectTab(owner);
      expect(app.state.pages, [destination], reason: reason);
      expect(find.byType(page), findsOneWidget, reason: reason);

      app.commands.popToRoot(owner);
      await app.selectTab(ShellTab.home);
      expect(find.text('root of home'), findsOneWidget, reason: reason);
    }
    await teardownTree(tester);
  });
}

void _aboveFrameTest() {
  testWidgets('every page above the frame from the effects queue covers it, '
      'and the tab below is as it was when it leaves', (tester) async {
    final app = await _App.show(tester);
    for (final (:destination, :page, :above, tab: _, takesPlace: _)
        in destinationRows) {
      if (!above) continue;
      final reason = '${destination.runtimeType} with $page';

      await app.openThroughQueue(destination);
      final shown = find.byType(page!);
      expect(shown, findsOneWidget, reason: reason);
      expect(find.text('root of home'), findsNothing, reason: reason);
      expect(app.state.tab, ShellTab.home, reason: reason);
      expect(app.state.pages, isEmpty, reason: reason);

      Navigator.of(tester.element(shown)).pop();
      await app.draw();
      expect(shown, findsNothing, reason: reason);
      expect(find.text('root of home'), findsOneWidget, reason: reason);
    }
    await teardownTree(tester);
  });
}

void _goneTests() {
  testWidgets('an album or artist that is not in the library shows a sentence, '
      'and Back leaves it', (tester) async {
    final app = await _App.show(tester);
    for (final (destination, sentence, back) in [
      (
        const OpenAlbum(AlbumScope(artistId: 4, albumId: 77)),
        albumGoneMessage,
        buttonNamed('Back').hitTestable(),
      ),
      (
        const OpenArtist(ArtistScope(artistId: 77)),
        artistGoneMessage,
        find.byTooltip('Back'),
      ),
    ]) {
      await app.openThroughQueue(destination);
      expect(app.state.pages, [destination]);
      expect(find.text(sentence), findsOneWidget);

      await tester.tap(back);
      await app.draw();
      expect(app.state.pages, isEmpty);
      expect(find.text(sentence, skipOffstage: false), findsNothing);
      expect(find.text('root of home'), findsOneWidget);
    }
    await teardownTree(tester);
  });
}
