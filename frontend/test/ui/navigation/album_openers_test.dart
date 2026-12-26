import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/feed/feed.dart';
import 'package:frontend/ui/feed/see_all_recents_controller.dart';
import 'package:frontend/ui/feed/see_all_recents_page.dart';
import 'package:frontend/ui/home/home_controller.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/listening_stats/listening_stats_controller.dart';
import 'package:frontend/ui/listening_stats/stats_ranked_card.dart';
import 'package:frontend/ui/listening_stats_page.dart';
import 'package:frontend/ui/search_page.dart';

import '../../helpers/fake_home_controls.dart';
import '../../helpers/pump_app.dart';
import '../../helpers/signed_in_app.dart';
import '../fake_listening_stats_controls.dart';
import '../fake_see_all_recents_controls.dart';
import '../listening_stats/stats_page_harness.dart' show sevenDays;
import '../shell/signed_in_stage.dart';

late SignedInStage _stage;

/// Every way to the page of an album.
void main() {
  _stage = SignedInStage();
  _openerTests();
}

/// 'Remote Album' of the library of [SignedInStage].
const _album = AlbumUI(
  id: 20,
  artistId: 2,
  name: 'Remote Album',
  artist: 'Streaming Artist',
);

/// A page from which [open] opens [_album].
typedef _Opener = ({
  Widget page,
  List<Override> overrides,
  Future<void> Function(WidgetTester tester) open,
});

Future<void> _tapAlbum(WidgetTester tester) async {
  final name = find.text('Remote Album').first;
  await tester.ensureVisible(name);
  await tester.tap(name);
}

final _openers = <String, _Opener Function()>{
  'the Albums page': () =>
      (page: const AlbumsBrowsePage(), overrides: const [], open: _tapAlbum),
  'Search': () => (
    page: const SearchPage(),
    overrides: const [],
    open: (tester) async {
      await typeSearch(tester, 'Remote Album');
      // The field has the same words.
      await tester.tap(
        find.descendant(
          of: find.byType(ListView),
          matching: find.text('Remote Album'),
        ),
      );
    },
  ),
  'Home': () => (
    page: const HomePage(),
    overrides: [
      homeControlsProvider.overrideWithValue(
        FakeHomeControls(const HomeRecentsReady([AlbumEntity(_album)])),
      ),
    ],
    open: _tapAlbum,
  ),
  'See all recents': () => (
    page: const SeeAllRecentsPage(initialDownloaded: false),
    overrides: [
      seeAllRecentsControllerFactoryProvider.overrideWithValue(
        ({required initialDownloaded}) =>
            FakeSeeAllRecentsControls()
              ..show(entities: const [AlbumEntity(_album)]),
      ),
    ],
    open: _tapAlbum,
  ),
  'Listening stats': () => (
    page: const ListeningStatsPage(),
    overrides: [
      listeningStatsControllerFactoryProvider.overrideWithValue(
        () => FakeListeningStatsControls()
          ..lists = const StatsTopLists(
            tracks: [],
            artists: [],
            albums: [
              StatsRankedCard(
                entity: AlbumEntity(_album),
                rank: 1,
                listeningSeconds: 3600,
                qualifiedPlays: 4,
                unavailable: false,
              ),
            ],
          )
          ..show(StatsReady(sevenDays(), hasHistory: true, pendingListens: 0)),
      ),
      historyDiagnosticsProvider.overrideWith(
        (_) => const Stream<HistoryDiagnostics>.empty(),
      ),
    ],
    open: _tapAlbum,
  ),
  'the effects queue': () => (
    page: const Scaffold(),
    overrides: const [],
    open: (tester) async => effectsOf(
      tester,
    ).open(const OpenAlbum(AlbumScope(artistId: 2, albumId: 20))),
  ),
};

void _openerTests() {
  for (final MapEntry(key: name, value: opener) in _openers.entries) {
    testWidgets('an album opened from $name is the album page', (tester) async {
      final (:page, :overrides, :open) = opener();
      await _stage.show(
        tester,
        size: const Size(1200, 3200),
        home: signedInAppWith(page),
        overrides: overrides,
      );

      await open(tester);
      await tester.pumpAndSettle();

      final shown = find.byType(AlbumPage);
      expect(shown, findsOneWidget);
      expect(
        tester.widget<AlbumPage>(shown).album,
        const AlbumScope(artistId: 2, albumId: 20),
      );
      expect(find.byType(AppBar), findsNothing);
      await teardownTree(tester);
    });
  }
}
