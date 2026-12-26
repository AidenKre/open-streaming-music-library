import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/fake_library_actions.dart';
import '../../helpers/fake_recents_pager.dart' show track;
import '../../helpers/queued_destinations.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/short_timers.dart';
import '../recently_added/recently_added_harness.dart';
import '../search/search_harness.dart';

const _anchor = Rect.fromLTWH(10, 20, 300, 56);
const _artist = ArtistItem(ArtistUI(id: 9, name: 'Ann'));
const _album = AlbumItem(AlbumUI(id: 9, artistId: 4, name: 'Moth'));

CollectionMarks _collection({required bool canPlay}) => (
  canPlay: canPlay,
  isDownloading: false,
  savedCounts: null,
  isPlaying: false,
);

TrackMarks _marks({bool canPlay = true, bool offersDownload = true}) => (
  download: const NotDownloaded(),
  offersDownload: offersDownload,
  unsupportedCodec: null,
  canPlay: canPlay,
  isPlaying: false,
  isConverting: false,
);

/// An artist and an album with one id, of which only the album can play, and
/// the tracks 'm1', 'm2' (saved) and 'm3' (cannot play). Its state is whether
/// a start is out.
class _Page extends ViewModel<bool> with LibraryRowPresses<bool> {
  final m1 = TrackItem(track('m1'));
  final m2 = TrackItem(track('m2'));
  final m3 = TrackItem(track('m3'));

  /// What the next start plays from, which changes with the shown list.
  String shown = 'first';
  bool downloadedOnly = false;

  @override
  bool build() => false;

  @override
  bool currentState() => runner.busy;

  @override
  bool get isDownloadedOnly => downloadedOnly;

  @override
  RowsOfKind? rowsOf(MediaKind kind) => switch (kind) {
    MediaKind.artists => (
      items: [_artist],
      collections: {'9': _collection(canPlay: false)},
    ),
    MediaKind.albums => (
      items: [_album],
      collections: {'9': _collection(canPlay: true)},
    ),
    MediaKind.tracks => (items: [m1, m2, m3], collections: const {}),
    MediaKind.singles => null,
  };

  @override
  Map<String, TrackMarks> get trackMarks => {
    'm1': _marks(),
    'm2': _marks(offersDownload: false),
    'm3': _marks(canPlay: false, offersDownload: false),
  };

  @override
  PlaybackStart startFrom(MediaKind kind, TrackUI track) {
    final source = shown;
    return (actions) => actions.playFromList([track], 0, source: source);
  }
}

final _pageProvider = NotifierProvider<_Page, bool>(_Page.new);

({ProviderContainer container, _Page page, FakeLibraryActions actions})
_open() {
  final actions = FakeLibraryActions();
  final container = ProviderContainer.test(
    overrides: [libraryActionsProvider.overrideWithValue(actions)],
  );
  container.listen(_pageProvider, (_, _) {});
  return (
    container: container,
    page: container.read(_pageProvider.notifier),
    actions: actions,
  );
}

/// Runs [press], which starts an action, and waits until that has ended.
Future<void> _run(ProviderContainer container, void Function() press) async {
  final ended = Completer<void>();
  final watch = container.listen(_pageProvider, (_, isBusy) {
    if (!isBusy) ended.complete();
  });
  press();
  await ended.future;
  watch.close();
}

Future<void> _tryAgain(ProviderContainer container) =>
    _run(container, () => queuedToasts(container).last.action!.onPressed());

void main() {
  _openTests();
  _canPlayTests();
  _tryAgainTests();
  _downloadTests();
  _searchTryAgainTests();
  _seeAllTryAgainTests();
  _recentlyAddedTryAgainTests();
}

void _openTests() {
  test('a tap opens the artist or album, and each way to the menu opens that '
      'of the row, with the filter of the page', () {
    final h = _open();
    h.page
      ..tapRow(MediaKind.artists, '9')
      ..tapRow(MediaKind.albums, '9')
      ..tapRow(MediaKind.tracks, 'no such row')
      ..tapRow(MediaKind.singles, 'm1')
      ..longPressRow(MediaKind.artists, '9', _anchor)
      ..rightClickRow(MediaKind.albums, '9', _anchor)
      ..pressRowMore(MediaKind.singles, 'm1', _anchor);
    h.page.downloadedOnly = true;
    h.page.pressRowMore(MediaKind.tracks, 'm1', _anchor);

    const artist = ArtistScope(artistId: 9);
    const album = AlbumScope(artistId: 4, albumId: 9);
    expect(queuedDestinations(h.container), [
      const OpenArtist(artist),
      const OpenAlbum(album),
      const OpenItemMenu(LibraryItemSubject(artist), _anchor),
      const OpenItemMenu(LibraryItemSubject(album), _anchor),
      OpenItemMenu(
        LibraryItemSubject(h.page.m1.scope, downloadedOnly: true),
        _anchor,
      ),
    ]);
    expect(h.actions.calls, isEmpty);
  });
}

void _canPlayTests() {
  test('only a row that can play is started or queued, also when an artist '
      'and an album have one id', () async {
    final h = _open();
    h.page
      ..tapRow(MediaKind.tracks, 'm3')
      ..pressRowAction(MediaKind.tracks, 'm3', ItemActionKind.playNext)
      ..pressRowAction(MediaKind.artists, '9', ItemActionKind.playNext)
      ..pressRowAction(MediaKind.albums, '9', ItemActionKind.getInfo);
    expect(h.actions.calls, isEmpty);

    await _run(
      h.container,
      () =>
          h.page.pressRowAction(MediaKind.albums, '9', ItemActionKind.playNext),
    );
    await _run(h.container, () => h.page.tapRow(MediaKind.tracks, 'm1'));
    expect(h.actions.calls, [
      'playNext album(4,9)',
      'playFromList m1 @0 first',
    ]);
  });
}

void _tryAgainTests() {
  test('Try again starts what was pressed, from the list and with the filter '
      'of that time', () async {
    final h = _open();
    h.actions
      ..playOutcome = Failed(StateError('no queue'))
      ..scopeOutcome = Failed(StateError('no queue'));

    await _run(h.container, () => h.page.tapRow(MediaKind.tracks, 'm1'));
    h.page.shown = 'second';
    await _tryAgain(h.container);

    await _run(
      h.container,
      () => h.page.pressRowAction(
        MediaKind.albums,
        '9',
        ItemActionKind.addToQueue,
      ),
    );
    h.page.downloadedOnly = true;
    await _tryAgain(h.container);

    expect(h.actions.calls, [
      'playFromList m1 @0 first',
      'playFromList m1 @0 first',
      'addToQueue album(4,9)',
      'addToQueue album(4,9)',
    ]);
  });
}

void _downloadTests() {
  test('only a track that offers it is downloaded', () async {
    final h = _open();
    h.page
      ..pressRowDownload(MediaKind.artists, '9')
      ..pressRowDownload(MediaKind.albums, '9')
      ..pressRowDownload(MediaKind.tracks, 'm2')
      ..pressRowDownload(MediaKind.singles, 'm1');
    await _run(
      h.container,
      () => h.page.pressRowDownload(MediaKind.tracks, 'm1'),
    );
    expect(h.actions.calls, ['download track(m1)']);
  });
}

void _searchTryAgainTests() {
  test(
    'Try again on Search plays the section as it was tapped, also after '
    'another search',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      h.actions.playOutcome = Failed(StateError('no queue'));
      await h.search('moth');
      await h.run(() => h.commands.tapRow(MediaKind.tracks, 'm1'));
      await h.search('glow');
      await h.run(queuedToasts(h.container).last.action!.onPressed);
      const call = 'playFromList m1,m2,s1,a1 @0 search';
      expect(h.actions.calls, [call, call]);
    }),
  );
}

void _seeAllTryAgainTests() {
  test(
    'Try again on a See all page plays the list that was tapped, also after '
    'the filter changed',
    withoutShortWaits(() async {
      const all = (
        search: SearchSeeAll(MediaKind.tracks, query: 'moth'),
        downloadedOnly: false,
        isFilteredByOffline: false,
      );
      final h = await SearchHarness.create();
      h.actions.playOutcome = Failed(StateError('no queue'));
      await h.open(all);
      await h.run(() => h.on(all).tapRow(MediaKind.tracks, 'm1'));
      h.on(all).pressDownloaded();
      await h.pageShows(all, (state) => state.isDownloadedOnly && state.isRead);
      await h.run(queuedToasts(h.container).last.action!.onPressed);
      expect(h.actions.lists, hasLength(2));
      expect(h.actions.lists.last, h.actions.lists.first);
    }),
  );
}

void _recentlyAddedTryAgainTests() {
  test('Try again on Recently added plays the list that was tapped, also after '
      'the filter changed', () async {
    final h = await RecentlyAddedHarness.create();
    h.actions.playOutcome = Failed(StateError('no queue'));
    await h.open();
    await h.run((commands) => commands.tapRow(MediaKind.tracks, 's1'));
    h.commands().pressDownloaded();
    await h.shows((state) => state.isDownloadedOnly && state.isRead);
    final retry = queuedToasts(h.container).last.action!.onPressed;
    await h.run((_) => retry());
    final tapped = QueryList(
      ListQuery(kind: MediaKind.tracks, sort: LibrarySort.dateAdded),
    );
    expect(h.actions.lists, [tapped, tapped]);
  });
}
