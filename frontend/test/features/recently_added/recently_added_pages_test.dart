import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../../helpers/close_top_page.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import 'recently_added_harness.dart';

const _openAlbums = OpenSeeAll(
  RecentlyAddedSeeAll(MediaKind.albums),
  downloadedOnly: true,
);

void main() {
  _keepTests();
  _endTests();
}

void _keepTests() {
  test('two pages that are open on two tabs keep their own tab, order and '
      'filter while neither is drawn', () async {
    final h = await RecentlyAddedHarness.create();
    final albums = pageOn(MediaKind.albums, downloadedOnly: true);
    final navigation = h.container.read(navigationCommandsProvider)
      ..open(const OpenRecentlyAdded())
      ..open(_openAlbums, tab: ShellTab.library);
    await h.open();
    await h.open(albums);

    await h.show(MediaKind.tracks);
    h.commands().chooseSort(LibrarySort.year);
    await h.shows((state) => state.names.firstOrNull == 'Kelp');
    h.commands(albums).chooseSort(LibrarySort.title);
    await h.shows(
      (state) => state.list.sort == LibrarySort.title && state.isRead,
      page: albums,
    );

    h
      ..leave()
      ..leave(albums);
    navigation.selectTab(ShellTab.search);
    // What every page watches changes while none is drawn.
    h
      ..goOffline()
      ..goOnline()
      ..player.moveTo(1);
    await h.container.pump();

    final first = h.listen();
    expect(
      (first.tab, first.list.sort, first.isDownloadedOnly),
      (MediaKind.tracks, LibrarySort.year, false),
    );
    final second = h.listen(albums);
    expect(
      (second.tab, second.list.sort, second.isDownloadedOnly),
      (MediaKind.albums, LibrarySort.title, true),
    );
    expect(second.names, ['Cove', 'Dune']);
  });

  test('going offline while a page is not drawn turns its filter on '
      'too', () async {
    final h = await RecentlyAddedHarness.create();
    h.container
        .read(navigationCommandsProvider)
        .open(const OpenRecentlyAdded());
    await h.open();
    await h.show(MediaKind.albums);
    h.leave();
    h.goOffline();
    await h.container.pump();
    h.listen();
    final state = await h.showsRows(['Cove', 'Dune']);
    expect(state.isDownloadedOnly, isTrue);
  });
}

void _endTests() {
  test('a page that is closed ends with all it watches, and what it started '
      'still tells how it ended', () async {
    final h = await RecentlyAddedHarness.create();
    h.container
        .read(navigationCommandsProvider)
        .open(const OpenRecentlyAdded());
    await h.open();
    final gate = Completer<void>();
    h.actions
      ..startGate = gate.future
      ..scopeOutcome = const RejectedEmpty();
    h.commands().pressPlayAll();
    expect(h.reads.openLists, 4);

    h.leave();
    closeTopPage(h.container);
    await turnsUntil(() => h.reads.openLists == 0, reason: 'the last watch');
    expect(h.container.exists(recentlyAddedStateProvider(allPage)), isFalse);

    gate.complete();
    await turnsUntil(
      () => queuedToasts(h.container).isNotEmpty,
      reason: 'the toast',
    );
    expect(
      [for (final toast in queuedToasts(h.container)) toast.message],
      ['Nothing to play here right now.'],
    );
  });

  test("Home's section stays while it is not drawn, and ends with the "
      'session', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open(homeSection);
    h.commands(homeSection).setDownloadedOnly(true);
    final shown = await h.shows(
      (state) => state.isDownloadedOnly && state.isRead,
      page: homeSection,
    );
    h.leave(homeSection);
    await h.container.pump();
    expect(h.listen(homeSection), shown);
    expect(h.reads.openLists, 1);

    h.container.dispose();
    await turnsUntil(() => h.reads.openLists == 0, reason: 'the last watch');
  });
}
