import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/recently_added/viewmodel/build_recently_added_state.dart';
import 'package:frontend/features/recently_added/viewmodel/recently_added_commands.dart';
import 'package:frontend/features/recently_added/viewmodel/recently_added_reading.dart';
import 'package:frontend/features/recently_added/viewmodel/recently_added_sorts.dart';
import 'package:frontend/features/recently_added/viewmodel/recently_added_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/session_service.dart';
import 'package:riverpod/riverpod.dart';

/// What was added to the library lately.
class RecentlyAddedViewModel extends ViewModel<RecentlyAddedState>
    implements RecentlyAddedCommands {
  /// A page, which lives as long as it is open on some tab.
  RecentlyAddedViewModel.ofPage(RecentlyAddedPageKey page)
    : _page = _destinationOf(page),
      _tab = page.tab,
      _filters = BrowseFilters(downloaded: page.downloadedOnly);

  /// Home's section: the first rows of the list of tracks. It lives as long as
  /// the session.
  RecentlyAddedViewModel.ofHomeSection()
    : _page = null,
      _tab = MediaKind.tracks,
      _filters = const BrowseFilters(policy: OfflineFilterPolicy.manual);

  /// Null for Home's section.
  final Destination? _page;

  /// Null for All.
  MediaKind? _tab;

  /// The orders chosen, by their tab.
  final _sorts = <MediaKind, LibrarySort>{};
  BrowseFilters _filters;
  bool _wasOffline = false;

  late final _runner = LibraryActionRunner(
    () => ref,
    onBusy: (_) => state = _currentState(),
  );
  late RecentlyAddedReading _reading;
  late int _nowUtcMs;

  bool get _isPage => _page != null;

  @override
  RecentlyAddedState build() {
    if (_page case final page?) keepWhileOpen(ref, page);
    final isOffline = ref.watch(recentlyAddedOfflineProvider);
    _filters = _filters.withConnection(
      wasOffline: _wasOffline,
      isOffline: isOffline,
    );
    _wasOffline = isOffline;
    _reading = ref.watch(
      recentlyAddedReadingProvider((
        tab: _tab,
        sort: _sorts[_tab] ?? LibrarySort.dateAdded,
        filter: LibraryFilter.ofDownloadedOnly(_filters.downloaded),
        hasOnlyFirstRows: !_isPage,
      )),
    );
    // Another day may have begun since.
    ref.watch(recentlyAddedFrontProvider(_page));
    _nowUtcMs = ref.watch(clockProvider).nowUtcMs();
    return _currentState();
  }

  RecentlyAddedState _currentState() => buildRecentlyAddedState(
    _reading,
    nowUtcMs: _nowUtcMs,
    isBusy: _runner.busy,
  );

  @override
  void pressTab(MediaKind? tab) {
    if (!_isPage || tab == _tab) return;
    _tab = tab;
    ref.invalidateSelf();
  }

  @override
  void pressSeeAll(MediaKind kind) => pressTab(kind);

  @override
  void chooseSort(LibrarySort sort) {
    final tab = _tab;
    if (!_isPage || tab == null) return;
    if (tab.recentlyAddedSorts.every((option) => option.sort != sort)) return;
    _sorts[tab] = sort;
    ref.invalidateSelf();
  }

  @override
  void pressDownloaded() {
    if (_isPage) _setDownloaded(!state.isDownloadedOnly);
  }

  @override
  void setDownloadedOnly(bool value) {
    if (!_isPage) _setDownloaded(value);
  }

  void _setDownloaded(bool value) {
    _filters = _filters.userSetDownloaded(value);
    ref.invalidateSelf();
  }

  @override
  void pressPlayAll() {
    if (!state.canPlay) return;
    final list = QueryList(_reading.playedQuery);
    unawaited(_runner.run((actions) => actions.playList(list)));
  }

  @override
  void pressShuffleAll() {
    if (!state.canPlay) return;
    final list = QueryList(_reading.playedQuery);
    unawaited(_runner.run((actions) => actions.shuffleList(list)));
  }

  @override
  void pressRefresh() {
    if (!state.canRefresh) return;
    unawaited(ref.read(sessionServiceProvider).syncLibrary());
  }

  @override
  void pressSettings() => _goTo(const OpenSettings());

  @override
  void retry() {
    for (final list in _reading.lists.values) {
      if (list.rows.failed) {
        ref.read(recentlyAddedRowsProvider(list.key)).retry();
      }
    }
  }

  @override
  void loadMore() {
    // The first rows have been asked for already.
    if (state.status != const ReadyStatus()) return;
    if (!_isPage || _tab == null) return;
    final list = _reading.lists.values.single;
    ref.read(recentlyAddedRowsProvider(list.key)).loadMore();
  }

  /// The item [id] in the shown list of [kind]; null when there is none.
  LibraryItem? _find(MediaKind kind, String id) => _reading
      .lists[kind]
      ?.rows
      .items
      .map((added) => added.item)
      .where((item) => item.id == id)
      .firstOrNull;

  bool _canPlay(MediaKind kind, LibraryItem item) =>
      _reading.lists[kind]?.collections[item.id]?.canPlay ??
      _reading.tracks[item.id]?.canPlay ??
      false;

  void _goTo(Destination page) => ref.read(effectsCommandsProvider).open(page);

  @override
  void tapRow(MediaKind kind, String id) {
    final item = _find(kind, id);
    switch (item) {
      case null:
        return;
      case ArtistItem(:final scope):
        _goTo(OpenArtist(scope));
      case AlbumItem(:final scope):
        _goTo(OpenAlbum(scope));
      case TrackItem(:final track):
        if (!_canPlay(kind, item)) return;
        final query = _reading.lists[kind]!.key.query;
        unawaited(_runner.run((actions) => actions.playFrom(query, track)));
    }
  }

  @override
  void longPressRow(MediaKind kind, String id, Rect anchor) =>
      _openRowMenu(kind, id, anchor);

  @override
  void rightClickRow(MediaKind kind, String id, Rect anchor) =>
      _openRowMenu(kind, id, anchor);

  @override
  void pressRowMore(MediaKind kind, String id, Rect anchor) =>
      _openRowMenu(kind, id, anchor);

  void _openRowMenu(MediaKind kind, String id, Rect anchor) {
    if (_find(kind, id)?.scope case final scope?) {
      final subject = LibraryItemSubject(
        scope,
        downloadedOnly: state.isDownloadedOnly,
      );
      _goTo(OpenItemMenu(subject, anchor));
    }
  }

  @override
  void pressRowAction(MediaKind kind, String id, ItemActionKind action) {
    final item = _find(kind, id);
    if (item == null || !_canPlay(kind, item)) return;
    final isDownloadedOnly = state.isDownloadedOnly;
    if (action.enqueue case final enqueue?) {
      unawaited(
        _runner.run(
          (actions) =>
              enqueue(actions, item.scope, downloadedOnly: isDownloadedOnly),
        ),
      );
    }
  }

  @override
  void pressRowDownload(MediaKind kind, String id) {
    final item = _find(kind, id);
    if (item is! TrackItem) return;
    if (_reading.tracks[id]?.offersDownload ?? false) {
      unawaited(_runner.download(item.scope));
    }
  }
}

Destination _destinationOf(RecentlyAddedPageKey page) => switch (page) {
  (:final tab?, :final downloadedOnly) => OpenSeeAll(
    RecentlyAddedSeeAll(tab),
    downloadedOnly: downloadedOnly,
  ),
  (tab: null, :final downloadedOnly) => OpenRecentlyAdded(
    downloadedOnly: downloadedOnly,
  ),
};

final recentlyAddedStateProvider = NotifierProvider.autoDispose
    .family<RecentlyAddedViewModel, RecentlyAddedState, RecentlyAddedPageKey>(
      RecentlyAddedViewModel.ofPage,
    );

final recentlyAddedCommandsProvider = Provider.autoDispose
    .family<RecentlyAddedCommands, RecentlyAddedPageKey>(
      (ref, page) => ref.watch(recentlyAddedStateProvider(page).notifier),
    );

final recentlyAddedSectionStateProvider =
    NotifierProvider<RecentlyAddedViewModel, RecentlyAddedState>(
      RecentlyAddedViewModel.ofHomeSection,
    );

final recentlyAddedSectionCommandsProvider = Provider<RecentlyAddedCommands>(
  (ref) => ref.watch(recentlyAddedSectionStateProvider.notifier),
);
