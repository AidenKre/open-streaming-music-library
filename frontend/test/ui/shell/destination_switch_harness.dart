import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/settings/settings.dart' show SyncStoragePage;
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/external_browser.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/conversion_controller.dart';
import 'package:frontend/ui/conversions_page.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/duplicates/duplicates_page.dart';
import 'package:frontend/ui/edit_controller.dart';
import 'package:frontend/ui/feed/see_all_recents_page.dart';
import 'package:frontend/ui/integrations/integrations_page.dart';
import 'package:frontend/ui/listening_stats_page.dart';
import 'package:frontend/ui/manage_library/manage_library_page.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/uploads/upload_review_page.dart';
import 'package:frontend/ui/uploads/uploads_page.dart';

import '../../features/deletion_review/view/deletion_review_samples.dart';
import '../../helpers/fake_deletion_review_commands.dart';
import '../../helpers/fake_external_browser.dart';
import '../../helpers/fake_item_menu_commands.dart';
import '../../helpers/signed_in_app.dart';
import '../fake_conversion_controls.dart';
import '../fake_session_controls.dart';

const albumScope = AlbumScope(artistId: 4, albumId: 9);
const artistScope = ArtistScope(artistId: 4);
final song = TrackUI(
  uuidId: 'u1',
  title: 'Song',
  artist: 'Ann',
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  duration: 180,
  bitrateKbps: 900,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);
final songScope = TrackScope(song);
final songsScope = TracksScope([song]);
final deletion = DeletionRequest(
  const [SelectedTrack(uuid: 'u1', baseRevision: 3)],
  details: const {
    'u1': ['FLAC'],
  },
);

/// What the switch answers to one destination.
///
/// - [page] is a widget that its page shows; null when it opens none.
/// - [tab] is the tab it belongs to; null when that is the shown one.
/// - [above] is true for a page that covers the frame and is on no tab.
typedef DestinationRow = ({
  Destination destination,
  Type? page,
  ShellTab? tab,
  bool above,
  bool takesPlace,
});

DestinationRow _page(Destination destination, Type page, {ShellTab? tab}) => (
  destination: destination,
  page: page,
  tab: tab,
  above: false,
  takesPlace: true,
);

DestinationRow _above(Destination destination, Type page) => (
  destination: destination,
  page: page,
  tab: null,
  above: true,
  takesPlace: true,
);

DestinationRow _root(Destination destination, ShellTab tab) => (
  destination: destination,
  page: null,
  tab: tab,
  above: false,
  takesPlace: true,
);

DestinationRow _action(Destination destination, {required bool takesPlace}) => (
  destination: destination,
  page: null,
  tab: null,
  above: false,
  takesPlace: takesPlace,
);

/// At least one row for every destination type.
final destinationRows = <DestinationRow>[
  _root(const OpenLibrary(), .library),
  _page(
    const OpenLibrary(tab: MediaKind.tracks),
    TracksBrowsePage,
    tab: .library,
  ),
  _page(const OpenAlbum(albumScope), AlbumPage),
  _page(const OpenArtist(artistScope), ArtistPage),
  _page(const OpenRecentlyPlayed(), SeeAllRecentsPage),
  _page(const OpenRecentlyAdded(), TracksBrowsePage),
  _root(const OpenSearch(), .search),
  _page(
    const OpenSeeAll(RecentlyPlayedSeeAll(MediaKind.tracks)),
    SeeAllRecentsPage,
  ),
  _page(
    const OpenSeeAll(RecentlyAddedSeeAll(MediaKind.albums)),
    TracksBrowsePage,
  ),
  _page(
    const OpenSeeAll(SearchSeeAll(MediaKind.artists, query: 'a')),
    SearchPage,
  ),
  _page(OpenGetInfo(songScope), GetInfoPage),
  _page(const OpenGetInfo(albumScope), GetInfoCollectionPage),
  _action(const OpenEditConflict(), takesPlace: false),
  _action(const OpenPlayer(), takesPlace: true),
  _root(const OpenQueue(), .queue),
  _above(const OpenSettings(), SettingsPage),
  _page(const OpenSyncDiagnostics(), SyncStoragePage),
  _above(const OpenIntegrations(), IntegrationsPage),
  _above(const OpenLicences(), LicensePage),
  _above(const OpenUploads(), UploadsPage),
  // A file list needs the Uploads page it is opened from.
  _above(
    const OpenUploadChildren(batchUuid: 'b1', itemUuid: 'i1'),
    UploadsPage,
  ),
  _above(OpenUploadReview(batchUuid: 'b1'), UploadReviewPage),
  _above(const OpenManageLibrary(), ManageLibraryPage),
  _action(OpenDeletionReview(deletion), takesPlace: false),
  _above(const OpenDeletionJobs(), ManageLibraryPage),
  _above(const OpenDuplicates(), DuplicatesPage),
  _page(const OpenDownloads(), DownloadsPage),
  _above(const OpenConversions(), ConversionsPage),
  _action(OpenConvert(songScope), takesPlace: false),
  _page(const OpenConvert(artistScope), ArtistPage),
  _page(const OpenStats(), ListeningStatsPage),
  _page(
    const OpenRanking(ItemKind.album, LocalAllTimeRange()),
    ListeningStatsPage,
  ),
  _above(const OpenChangeServer(), SettingsPage),
  _action(
    OpenItemMenu(LibraryItemSubject(songScope), Rect.zero),
    takesPlace: false,
  ),
  _action(const OpenExternalLink(LastfmTermsLink()), takesPlace: false),
];

/// The page the switch answers to [destination].
Widget pageOf(Destination destination) => switch (answerTo(destination)) {
  OpensPage(:final page) || OpensAboveFrame(:final page) => page,
  ShowsTabRoot() || RunsAction() => fail('$destination opens no page'),
};

/// Runs the switch below the session host and the frame's scope, with every
/// model behind the sheets faked. No sheet is built unless a test pumps:
/// [onSession] reads what an opened one would build. Pages are only in the
/// navigation [state].
class SwitchHarness {
  SwitchHarness(this.tester);

  final WidgetTester tester;
  final browser = FakeExternalBrowser();
  final conversions = FakeConversionControls();

  /// Where the panels of the frame are open.
  final area = PanelArea();

  /// What the item menus that were opened are about. Each is anchored and has
  /// the action Play.
  final menus = <ItemMenuSubject>{};

  /// The deletions whose reviews were opened. Each stays open.
  final reviews = <DeletionRequest>[];

  late BuildContext context;
  late WidgetRef ref;

  NavigatorState get session => Navigator.of(context);

  NavigationCommands get navigation => ref.read(navigationCommandsProvider);

  NavigationState get state => ref.read(navigationProvider);

  static Future<SwitchHarness> pump(
    WidgetTester tester, {
    List<Override> overrides = const [],
  }) async {
    final h = SwitchHarness(tester);
    await tester.pumpWidget(h._app(overrides));
    await tester.pump();
    return h;
  }

  Widget _app(List<Override> overrides) => ProviderScope(
    overrides: [
      sessionControlsProvider.overrideWithValue(FakeSessionControls()),
      externalBrowserProvider.overrideWithValue(browser),
      conversionControlsProvider.overrideWithValue(conversions),
      conflictedEditIssuesProvider.overrideWith((ref) async => <EditIssue>[]),
      rejectedEditIssuesProvider.overrideWith((ref) async => <EditIssue>[]),
      itemMenuStateProvider.overrideWithBuild((_, menu) {
        menus.add(menu.subject);
        return ItemMenuState(
          head: null,
          actions: const [ItemAction(.play, label: 'Play')],
          isAnchored: true,
          isOpen: true,
        );
      }),
      itemMenuCommandsProvider.overrideWith((_, _) => FakeItemMenuCommands()),
      deletionReviewStateProvider.overrideWithBuild((_, review) {
        reviews.add(review.request);
        return reviewSamples['one']!;
      }),
      deletionReviewCommandsProvider.overrideWith(
        (_, _) => FakeDeletionReviewCommands(),
      ),
      ...overrides,
    ],
    child: MaterialApp(
      builder: (_, navigator) => OsmlTheme(tokens: .dark, child: navigator!),
      home: signedInApp(
        root: PageFrameScope(
          panelArea: area,
          child: Consumer(
            builder: (context, ref, _) {
              this.context = context;
              this.ref = ref;
              return const Scaffold(body: Text('host'));
            },
          ),
        ),
      ),
    ),
  );

  /// The route on top of the session's navigator.
  Route<dynamic> get top {
    late Route<dynamic> found;
    session.popUntil((route) {
      found = route;
      return true;
    });
    return found;
  }

  /// Opens [destination] and lets what it started go on.
  Future<void> open(Destination destination) async {
    openDestination(context, ref, destination);
    await tester.idle();
  }

  /// Opens [destination], which must put a sheet above the shell and leave the
  /// tabs as they are. Gives what the sheet shows.
  Future<Widget> onSession(Destination destination) async {
    final before = top;
    final (tab, pages) = (state.tab, state.pages);
    await open(destination);
    final sheet = top;
    expect(sheet, isNot(same(before)), reason: '$destination opens a sheet');
    expect((state.tab, state.pages), (tab, pages), reason: 'the tabs');
    return (sheet as ModalBottomSheetRoute).builder(session.context);
  }

  void closeAll() => session.popUntil((route) => route.isFirst);
}
