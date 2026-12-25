import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/ui/navigation/library_routes.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

import '../../helpers/pump_app.dart';
import '../../helpers/signed_in_app.dart';
import '../fake_session_controls.dart';
import '../shell/destination_switch_harness.dart'
    show albumScope, artistScope, song, songScope;

void main() {
  _namedDestinations();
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
  SessionDestination.licences: OpenLicences(),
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

/// The tabs in the signed-in app, over [_answer]. Gives a context on the root
/// of the shown one.
Future<BuildContext> _pumpTab(WidgetTester tester) async {
  late BuildContext caller;
  await pumpApp(
    tester,
    signedInAppWith(
      Builder(
        builder: (context) {
          caller = context;
          return const Scaffold();
        },
      ),
    ),
    overrides: [
      sessionControlsProvider.overrideWithValue(FakeSessionControls()),
      destinationSwitchProvider.overrideWithValue(_answer),
    ],
  );
  return caller;
}

DestinationAnswer _answer(Destination destination) =>
    _ofSession.containsValue(destination)
    ? OpensAboveFrame(_PageOf(destination))
    : OpensPage(_PageOf(destination));

void _namedDestinations() {
  testWidgets('each function opens the page that the switch gives for its '
      'destination: the lists in the tab, the old session pages above the '
      'frame', (tester) async {
    expect(_browsed.keys, BrowseDestination.values);
    expect(_ofSession.keys, SessionDestination.values);
    for (final destination in _browsed.values) {
      expect(
        answerTo(destination),
        anyOf(
          isA<OpensPage>(),
          isA<ShowsTabRoot>().having((a) => a.tab, 'tab', ShellTab.library),
        ),
        reason: '${destination.runtimeType}',
      );
    }
    for (final destination in _ofSession.values) {
      expect(answerTo(destination), isA<OpensAboveFrame>());
    }
    final caller = await _pumpTab(tester);
    final session = Navigator.of(SessionHost.sheetContext(caller));
    final scope = ProviderScope.containerOf(caller, listen: false);

    Future<void> expectOpens(
      _Opener open,
      Destination destination, {
      required bool above,
    }) async {
      final reason = '${destination.runtimeType}';
      open(caller);
      await tester.pumpAndSettle();
      final page = find.byType(_PageOf);
      expect(page, findsOneWidget, reason: reason);
      expect(tester.widget<_PageOf>(page).destination, destination);
      expect(
        scope.read(navigationProvider).pages,
        above ? isEmpty : [destination],
        reason: reason,
      );
      final navigator = Navigator.of(tester.element(page));
      expect(navigator == session, above, reason: reason);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(page, findsNothing, reason: reason);
    }

    for (final (open, destination) in _ofTab) {
      await expectOpens(open, destination, above: false);
    }
    for (final MapEntry(:key, value: destination) in _ofSession.entries) {
      await expectOpens(
        (context) => openSession(context, key),
        destination,
        above: true,
      );
    }
    await teardownTree(tester);
  });
}
