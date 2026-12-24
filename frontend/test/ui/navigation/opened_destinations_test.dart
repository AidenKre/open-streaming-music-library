import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/navigation/library_routes.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

import '../../helpers/pump_app.dart';
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart' show BrowseHarness;
import '../fake_session_controls.dart';
import '../shell/destination_switch_harness.dart'
    show albumScope, artistScope, song, songScope;

void main() {
  _namedDestinations();
  _tabAtItsRoot();
}

/// Stands for the page of [destination].
class _PageOf extends StatelessWidget {
  const _PageOf(this.destination);

  final Destination destination;

  @override
  Widget build(BuildContext context) => const Scaffold();
}

typedef _Opener = void Function(BuildContext context);

const _browsed = {
  BrowseDestination.artists: OpenLibrary(),
  BrowseDestination.albums: OpenLibrary(tab: MediaKind.albums),
  BrowseDestination.tracks: OpenLibrary(tab: MediaKind.tracks),
  BrowseDestination.downloaded: OpenLibrary(downloadedOnly: true),
  BrowseDestination.listeningStats: OpenStats(),
};

const _ofSession = {
  SessionDestination.settings: OpenSettings(),
  SessionDestination.downloadProgress: OpenDownloads(),
  SessionDestination.conversions: OpenConversions(),
  SessionDestination.syncDiagnostics: OpenSyncDiagnostics(),
  SessionDestination.uploads: OpenUploads(),
  SessionDestination.manageLibrary: OpenManageLibrary(),
  SessionDestination.duplicates: OpenDuplicates(),
  SessionDestination.integrations: OpenIntegrations(),
};

/// What each function that opens a page in the caller's tab names.
final _ofTab = <(_Opener, Destination)>[
  (
    (context) => openArtistDetail(context, const ArtistUI(id: 4, name: 'Ann')),
    const OpenArtist(artistScope),
  ),
  (
    (context) => openAlbumDetail(context, const AlbumUI(id: 9, artistId: 4)),
    const OpenAlbum(albumScope),
  ),
  ((context) => openTrackInfo(context, song), OpenGetInfo(songScope)),
  for (final MapEntry(key: entry, value: destination) in _browsed.entries)
    ((context) => openBrowse(context, entry), destination),
  (
    (context) => openSeeAllRecents(context, initialDownloaded: true),
    const OpenRecentlyPlayed(downloadedOnly: true),
  ),
  (
    (context) => openSeeAllRecents(context, initialDownloaded: false),
    const OpenRecentlyPlayed(),
  ),
];

/// A tab in the signed-in app, whose switch is [answer]. Gives a context below
/// the tab's navigator.
Future<BuildContext> _pumpTab(
  WidgetTester tester,
  DestinationSwitch answer, {
  Widget Function(Widget home, List<Override> overrides)? wrap,
}) async {
  late BuildContext caller;
  await pumpApp(
    tester,
    signedInApp(
      root: Navigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (context) {
            caller = context;
            return const Scaffold();
          },
        ),
      ),
    ),
    overrides: [
      sessionControlsProvider.overrideWithValue(FakeSessionControls()),
      destinationSwitchProvider.overrideWithValue(answer),
    ],
    wrap: wrap,
  );
  return caller;
}

void _namedDestinations() {
  testWidgets('each function opens the page that the switch gives for its '
      'destination', (tester) async {
    expect(_browsed.keys, BrowseDestination.values);
    expect(_ofSession.keys, SessionDestination.values);
    for (final destination in [..._browsed.values, ..._ofSession.values]) {
      expect(
        answerTo(destination),
        anyOf(
          isA<OpensPage>(),
          isA<ShowsTabRoot>().having((a) => a.tab, 'tab', ShellTab.library),
        ),
        reason: '${destination.runtimeType}',
      );
    }
    final caller = await _pumpTab(
      tester,
      // A tab that is not on screen: the page is the caller's all the same.
      (destination) => OpensPage(_PageOf(destination), tab: ShellTab.library),
    );
    final tab = Navigator.of(caller);
    final session = Navigator.of(SessionHost.sheetContext(caller));
    expect(tab, isNot(same(session)));

    Future<void> expectOpens(
      _Opener open,
      Destination destination,
      NavigatorState navigator,
    ) async {
      open(caller);
      await tester.pumpAndSettle();
      final page = find.byType(_PageOf);
      expect(page, findsOneWidget, reason: '${destination.runtimeType}');
      expect(tester.widget<_PageOf>(page).destination, destination);
      expect(
        Navigator.of(tester.element(page)),
        same(navigator),
        reason: '${destination.runtimeType}',
      );
      navigator.pop();
      await tester.pumpAndSettle();
      expect(page, findsNothing);
    }

    for (final (open, destination) in _ofTab) {
      await expectOpens(open, destination, tab);
    }
    for (final MapEntry(:key, value: destination) in _ofSession.entries) {
      await expectOpens(
        (context) => openSession(context, key),
        destination,
        session,
      );
    }
    await teardownTree(tester);
  });
}

void _tabAtItsRoot() {
  testWidgets('the Library tab at its root opens as the Artists page on the '
      "caller's navigator", (tester) async {
    final db = testDatabase();
    final harness = (await tester.runAsync(() => BrowseHarness.create(db)))!;
    addTearDown(harness.dispose);
    final caller = await _pumpTab(
      tester,
      // For the albums too: the answer decides, not the wanted list.
      (_) => answerTo(const OpenLibrary()),
      wrap: (home, overrides) => harness.wrap(home, overrides: overrides),
    );
    for (final wanted in [
      BrowseDestination.artists,
      BrowseDestination.albums,
    ]) {
      openBrowse(caller, wanted);
      await tester.pumpAndSettle();
      final page = find.byType(ArtistsBrowsePage);
      expect(page, findsOneWidget, reason: '$wanted');
      final navigator = Navigator.of(tester.element(page));
      expect(navigator, same(Navigator.of(caller)), reason: '$wanted');
      navigator.pop();
      await tester.pumpAndSettle();
    }
    await teardownTree(tester);
  });
}
