import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/item_menu/view/item_menu_view.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/downloaded_tracks_page.dart';
import 'package:frontend/ui/get_info_page.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/listening_stats_page.dart';
import 'package:frontend/ui/navigation/library_routes.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:frontend/ui/shell/frame_tabs.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';
import 'package:frontend/ui/uploads/uploads_page.dart';
import 'package:frontend/ui/widgets/full_player.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import '../design/buttons.dart' show buttonNamed;
import 'app_frame_stage.dart' show setWindow;
import 'signed_in_stage.dart';

late SignedInStage _stage;

const _keptAlbum = OpenAlbum(AlbumScope(artistId: 1, albumId: 10));
const _remoteAlbum = OpenAlbum(AlbumScope(artistId: 2, albumId: 20));

/// What the frame, the effects queue and the old pages open, and where.
void main() {
  _stage = SignedInStage();
  _topBarTests();
  _downloadsTests();
  _queueTests();
  _homeEntryTests();
  _throughQueueTests();
  _fromTabTests();
  _fromAboveTests();
}

void _topBarTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width} px Settings and Uploads open over the '
        'whole frame, and Back returns to the tab', (tester) async {
      await _stage.show(tester, size: size);
      await openTab(tester, 'Search');
      for (final (name, type) in const [
        ('Settings', SettingsPage),
        ('Uploads', UploadsPage),
      ]) {
        await tester.tap(find.byTooltip(name));
        await drawMotion(tester);
        final page = find.byType(type);
        expect(page, findsOneWidget, reason: name);
        expect(isAboveFrame(tester, page), isTrue, reason: name);
        expect(tester.getRect(page), Offset.zero & size, reason: name);
        expect(navigationStateOf(tester).tab, ShellTab.search, reason: name);
        expect(navigationStateOf(tester).pages, isEmpty, reason: name);

        await tester.binding.handlePopRoute();
        await tester.pump(); // the page leaves just after Back is answered
        await drawMotion(tester);
        expect(page, findsNothing, reason: name);
        expect(find.byType(SearchPage), findsOneWidget, reason: name);
      }
      await teardownTree(tester);
    });
  }

  testWidgets('the link Settings of a wide frame opens it over the frame too', (
    tester,
  ) async {
    await _stage.show(tester, size: desktopWindow);
    await openTab(tester, 'Settings');
    expect(isAboveFrame(tester, find.byType(SettingsPage)), isTrue);
    await teardownTree(tester);
  });
}

void _downloadsTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width} px Downloads opens its page inside the frame '
        'on the shown tab, and its Back returns to the tab', (tester) async {
      await _stage.show(tester, size: size);
      await openTab(tester, 'Search');
      await tester.tap(find.byTooltip('Downloads'));
      await drawMotion(tester);
      final page = find.byType(DownloadsPage);
      expect(isAboveFrame(tester, page), isFalse);
      expect(navigationStateOf(tester).tab, ShellTab.search);
      expect(navigationStateOf(tester).pages, const [OpenDownloads()]);

      await tester.tap(buttonNamed('Back'));
      await drawMotion(tester);
      expect(page, findsNothing);
      expect(navigationStateOf(tester).pages, isEmpty);
      expect(find.byType(SearchPage), findsOneWidget);
      await teardownTree(tester);
    });
  }
}

/// Presses the tab or, in a wide frame, the link called [name].
Future<void> openTab(WidgetTester tester, String name) async {
  await tester.tap(_tabNamed(name));
  await tester.pumpAndSettle();
}

/// The tab or, in a wide frame, the link called [name].
Finder _tabNamed(String name) {
  final link = find.descendant(
    of: find.byType(WideTopBar),
    matching: find.text(name),
  );
  return link.evaluate().isEmpty ? frameTab(name) : link;
}

void _queueTests() {
  testWidgets('on a phone the tab Queue and the queue from the effects queue '
      'show the queue, without the top bar of the frame, and leave the other '
      'tab as it was', (tester) async {
    await _stage.show(tester);
    await _stage.play(tester);
    await openTab(tester, 'Library');
    await _openArtist(tester);
    for (final open in [
      () => tester.tap(frameTab('Queue')),
      () async => effectsOf(tester).open(const OpenQueue()),
    ]) {
      await open();
      await drawMotion(tester);
      expect(find.byType(QueuePage), findsOneWidget);
      expect(find.byType(FullPlayer), findsNothing);
      expect(frameTopBar, findsNothing);
      expect(navigationStateOf(tester).tab, ShellTab.queue);

      await openTab(tester, 'Library');
      expect(find.byType(ArtistPage), findsOneWidget);
    }
    await teardownTree(tester);
  });

  testWidgets('a wide window that has become narrow has the queue in its tab', (
    tester,
  ) async {
    await _stage.show(tester, size: desktopWindow);
    setWindow(tester, phoneWindow);
    await tester.pumpAndSettle();
    effectsOf(tester).open(const OpenQueue());
    await drawMotion(tester);
    expect(find.byType(QueuePage), findsOneWidget);
    expect(find.byType(FullPlayer), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('in a wide window Now playing, Queue and the queue from the '
      'effects queue open the old player over the tab that is shown', (
    tester,
  ) async {
    await _stage.show(tester, size: desktopWindow);
    await _stage.play(tester);
    await openTab(tester, 'Library');
    await _openArtist(tester);
    for (final (name, open) in [
      ('Now playing', () => tester.tap(buttonNamed('Now playing'))),
      ('Queue', () => tester.tap(buttonNamed('Queue'))),
      ('OpenQueue', () async => effectsOf(tester).open(const OpenQueue())),
    ]) {
      await open();
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget, reason: name);
      expect(find.byType(QueuePage), findsNothing, reason: name);
      expect(navigationStateOf(tester).tab, ShellTab.library, reason: name);
      expect(navigationStateOf(tester).pages, const [
        OpenArtist(ArtistScope(artistId: 2)),
      ], reason: name);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing, reason: name);
      expect(find.byType(ArtistPage), findsOneWidget, reason: name);
    }
    await teardownTree(tester);
  });

  _emptyQueueTests();
}

/// Not the artist that plays, whose page never stops moving.
Future<void> _openArtist(WidgetTester tester) async {
  openArtistDetail(
    tester.element(find.byType(ArtistsBrowsePage)),
    const ArtistUI(id: 2, name: 'Streaming Artist'),
  );
  await tester.pumpAndSettle();
}

void _emptyQueueTests() {
  testWidgets('on a phone Queue with nothing playing says that nothing is '
      'queued', (tester) async {
    await _stage.show(tester);
    await openTab(tester, 'Queue');
    expect(find.textContaining('Nothing queued.').hitTestable(), findsOne);
    await teardownTree(tester);
  });

  testWidgets('in a wide window Queue with nothing playing opens a sheet that '
      'says so, and Back gives the shown tab back', (tester) async {
    await _stage.show(tester, size: desktopWindow);
    await openTab(tester, 'Library');
    // The second one has no room for a queue beside the page.
    for (final window in const [desktopWindow, Size(1000, 800)]) {
      setWindow(tester, window);
      await tester.pumpAndSettle();
      await tester.tap(buttonNamed('Queue'));
      await tester.pumpAndSettle();
      expect(find.text('Nothing playing').hitTestable(), findsOneWidget);
      expect(tester.getSize(find.byType(FullPlayer)).height, greaterThan(0));
      expect(find.byType(QueuePage), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
      expect(navigationStateOf(tester).tab, ShellTab.library);
      expect(navigationStateOf(tester).pages, isEmpty);
      for (final name in ['Home', 'Library', 'Search']) {
        expect(_tabNamed(name).hitTestable(), findsOneWidget, reason: name);
      }
    }
    await teardownTree(tester);
  });
}

void _homeEntryTests() {
  testWidgets('each entry of Home opens its list on the Library tab, Artists '
      'as the root of it with nothing on top, and the statistics stay on '
      'Home', (tester) async {
    await _stage.show(tester);
    navigationOf(tester).open(_remoteAlbum, tab: ShellTab.library);
    for (final (entry, page, tab, pages) in const [
      ('artists', ArtistsBrowsePage, ShellTab.library, <Destination>[]),
      (
        'albums',
        AlbumsBrowsePage,
        ShellTab.library,
        [OpenLibrary(tab: MediaKind.albums)],
      ),
      (
        'tracks',
        TracksBrowsePage,
        ShellTab.library,
        [OpenLibrary(tab: MediaKind.tracks)],
      ),
      (
        'downloaded',
        DownloadedTracksPage,
        ShellTab.library,
        [OpenLibrary(downloadedOnly: true)],
      ),
      ('listening_stats', ListeningStatsPage, ShellTab.home, [OpenStats()]),
    ]) {
      navigationOf(tester).selectTab(ShellTab.home);
      await tester.pumpAndSettle();
      final card = find.byKey(ValueKey('entry.$entry'));
      await tester.ensureVisible(card);
      await tester.pumpAndSettle();
      await tester.tap(card);
      await drawMotion(tester);
      expect(find.byType(page), findsOneWidget, reason: entry);
      expect(isAboveFrame(tester, find.byType(page)), isFalse, reason: entry);
      expect(navigationStateOf(tester).tab, tab, reason: entry);
      expect(navigationStateOf(tester).pages, pages, reason: entry);
      navigationOf(tester).popToRoot(tab);
    }
    await teardownTree(tester);
  });
}

void _throughQueueTests() {
  testWidgets('a page of a tab from the effects queue first closes the page, '
      'the sheet and the question above the frame, which count as cancelled', (
    tester,
  ) async {
    await _stage.show(tester);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    final settings = tester.element(find.byType(SettingsPage));
    final answers = <String, String?>{};
    unawaited(
      showModalBottomSheet<String>(
        context: settings,
        builder: (_) => const Text('a sheet'),
      ).then((answer) => answers['sheet'] = answer),
    );
    unawaited(
      showDialog<String>(
        context: settings,
        builder: (_) => const Text('a question'),
      ).then((answer) => answers['question'] = answer),
    );
    await tester.pumpAndSettle();
    expect(find.text('a question'), findsOneWidget);

    effectsOf(tester).open(_keptAlbum);
    await tester.pumpAndSettle();
    expect(answers, {'sheet': null, 'question': null});
    for (final gone in [
      find.text('a question', skipOffstage: false),
      find.text('a sheet', skipOffstage: false),
      find.byType(SettingsPage, skipOffstage: false),
    ]) {
      expect(gone, findsNothing);
    }
    final album = find.byType(AlbumPage);
    expect(album, findsOneWidget);
    expect(isAboveFrame(tester, album), isFalse);
    expect(navigationStateOf(tester).tab, ShellTab.home);
    expect(navigationStateOf(tester).pages, [_keptAlbum]);
    await teardownTree(tester);
  });

  testWidgets('a menu from the effects queue lies over the mini player and '
      'ends above the tabs', (tester) async {
    await _stage.show(tester);
    await _stage.play(tester);
    effectsOf(
      tester,
    ).open(OpenItemMenu(LibraryItemSubject(_keptAlbum.album), Rect.zero));
    await tester.pumpAndSettle();
    expect(
      tester.getBottomLeft(find.byType(ItemMenu)).dy,
      tester.getTopLeft(find.byType(FrameTabs)).dy,
    );
    await teardownTree(tester);
  });
}

void _fromTabTests() {
  testWidgets('an old page inside a tab opens its album in that tab, on top of '
      'itself', (tester) async {
    await _stage.show(tester);
    effectsOf(tester).open(const OpenLibrary(tab: MediaKind.albums));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote Album'));
    await tester.pumpAndSettle();
    final album = find.byType(AlbumPage);
    expect(isAboveFrame(tester, album), isFalse);
    expect(navigationStateOf(tester).tab, ShellTab.library);
    expect(navigationStateOf(tester).pages, const [
      OpenLibrary(tab: MediaKind.albums),
      _remoteAlbum,
    ]);

    await tester.tap(buttonNamed('Back').hitTestable());
    await tester.pumpAndSettle();
    expect(find.byType(AlbumsBrowsePage), findsOneWidget);
    await teardownTree(tester);
  });
}

void _fromAboveTests() {
  testWidgets('what the old Settings opens lies on top of it, one page above '
      'the other, and Back returns to it page by page', (tester) async {
    await _stage.show(tester);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    final song = await _stage.song(tester, 'd1');

    openAlbumDetail(
      tester.element(find.byType(SettingsPage)),
      const AlbumUI(id: 10, artistId: 1),
    );
    await tester.pumpAndSettle();
    final album = find.byType(AlbumPage);
    expect(isAboveFrame(tester, album), isTrue);
    openTrackInfo(tester.element(album), song);
    await tester.pumpAndSettle();
    final info = find.byType(GetInfoPage);
    expect(isAboveFrame(tester, info), isTrue);
    expect(navigationStateOf(tester).tab, ShellTab.home);
    expect(navigationStateOf(tester).pages, isEmpty);

    for (final (left, shown) in [
      (info, album),
      (album, find.byType(SettingsPage)),
      (find.byType(SettingsPage), find.byType(HomePage)),
    ]) {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(left, findsNothing);
      expect(shown, findsOneWidget);
    }
    await teardownTree(tester);
  });
}
