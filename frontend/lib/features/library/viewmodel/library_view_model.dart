import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/library/viewmodel/build_library_state.dart';
import 'package:frontend/features/library/viewmodel/library_commands.dart';
import 'package:frontend/features/library/viewmodel/library_mode.dart';
import 'package:frontend/features/library/viewmodel/library_picked_actions.dart';
import 'package:frontend/features/library/viewmodel/library_reading.dart';
import 'package:frontend/features/library/viewmodel/library_sorts.dart';
import 'package:frontend/features/library/viewmodel/library_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/library_selection.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/search_text.dart';
import 'package:frontend/services/session_service.dart';
import 'package:riverpod/riverpod.dart';

typedef _ListAction =
    Future<PlaybackOutcome> Function(
      LibraryActionControls actions,
      PlayableList list,
    );

typedef _CollectionStart =
    Future<PlaybackOutcome> Function(ArtistScope artist, {bool downloadedOnly});

/// The Library page. It is the first page of its tab, so it lives as long as
/// the session: the tab, the orders, the search text, the filter, the picks
/// and the rows stay while another page is shown.
class LibraryViewModel extends ViewModel<LibraryState>
    implements LibraryCommands {
  late final _runner = LibraryActionRunner(() => ref, onBusy: _onBusy);
  late final _picked = LibraryPickedActions(
    () => ref,
    _runner,
    onEnd: () => _setMode(const BrowseMode()),
  );
  late LibraryReading _reading;
  MediaKind _tab = MediaKind.artists;

  /// The orders chosen, by their tab.
  final _sorts = <MediaKind, LibrarySort>{};

  BrowseFilters _filters = const BrowseFilters();
  bool _wasOffline = false;
  bool _isShufflingLibrary = false;
  LibraryMode _mode = const BrowseMode();
  int _openings = 0;
  late LibrarySelection _selection;

  @override
  LibraryState build() {
    final isOffline = ref.watch(offlineModeProvider);
    _filters = _filters.withConnection(
      wasOffline: _wasOffline,
      isOffline: isOffline,
    );
    _wasOffline = isOffline;
    _reading = watchLibraryReading(
      ref,
      ListQuery(
        kind: _tab,
        sort: _sorts[_tab] ?? _tab.firstSort,
        searchText: ref.watch(librarySearchTextProvider).text,
        filter: _filter,
      ),
      _mode,
    );
    _selection = ref.watch(librarySelectionProvider);
    // Rows that are not read yet leave the picks in the order they had.
    if (_reading.rows.hasFirstRows) {
      _selection.showRows(_tab, _reading.rows.items);
    }
    return _currentState();
  }

  LibraryState _currentState() => buildLibraryState(
    _reading,
    isBusy: _runner.busy,
    isShufflingLibrary: _isShufflingLibrary && _runner.busy,
    selection: _selection,
    openings: _openings,
  );

  void _onBusy(bool busy) => state = _currentState();

  LibraryFilter get _filter =>
      _mode.filterWith(isDownloadedOnly: _filters.downloaded);

  @override
  void openWith(OpenLibrary library) {
    final OpenLibrary(:tab, :pick, :downloadedOnly) = library;
    _tab = tab ?? (pick == null ? MediaKind.artists : MediaKind.albums);
    if (downloadedOnly) {
      _filters = _filters.userSetDownloaded(true);
    } else if (pick == null) {
      _filters = BrowseFilters.initial(
        isOffline: ref.read(offlineModeProvider),
      );
    }
    _searchText.clear();
    _openings++;
    _setMode(pick == null ? const BrowseMode() : PickMode(pick));
  }

  @override
  void pressAction(PageAction action) {
    if (!state.status.actions.contains(action)) return;
    switch (action) {
      case PageAction.uploadFiles:
        _goTo(const OpenUploads());
      case PageAction.browseServer:
        _setDownloaded(false);
      case PageAction.playOffline:
        _setDownloaded(true);
      case PageAction.shuffleDownloaded:
        unawaited(
          _runner.run((actions) => actions.shuffleList(downloadedLibrary)),
        );
      case PageAction.retrySync:
        unawaited(pressRefresh());
    }
  }

  @override
  void pressTab(MediaKind tab) {
    if (tab == _tab) return;
    _tab = tab;
    ref.invalidateSelf();
  }

  @override
  void chooseSort(LibrarySort sort) {
    if (_tab.sorts.every((option) => option.sort != sort)) return;
    _sorts[_tab] = sort;
    ref.invalidateSelf();
  }

  SearchText get _searchText => ref.read(librarySearchTextProvider);

  @override
  void changeSearchText(String text) => _searchText.change(text);

  @override
  void submitSearchText(String text) => _searchText.submit(text);

  @override
  void clearSearchText() => _searchText.clear();

  @override
  void pressDownloaded() {
    if (_mode is! PickMode) _setDownloaded(!_filters.downloaded);
  }

  void _setDownloaded(bool isOn) {
    _filters = _filters.userSetDownloaded(isOn);
    ref.invalidateSelf();
  }

  @override
  void pressPlayAll() => _startList((actions, list) => actions.playList(list));

  @override
  void pressShuffleAll() =>
      _startList((actions, list) => actions.shuffleList(list));

  void _startList(_ListAction action) {
    if (!state.canPlay) return;
    final list = QueryList(_reading.query);
    unawaited(_runner.run((actions) => action(actions, list)));
  }

  @override
  void pressShuffleLibrary() {
    final LibraryState(:shuffleLibrary, :isBusy) = state;
    if (shuffleLibrary == null || shuffleLibrary.offReason != null) return;
    if (isBusy) return;
    _isShufflingLibrary = true;
    unawaited(
      _runner
          .run((actions) => actions.shuffleList(wholeLibrary))
          .whenComplete(() => _isShufflingLibrary = false),
    );
  }

  @override
  void pressPlayArtist(String id) =>
      _startArtist(id, (actions) => actions.play);

  @override
  void pressShuffleArtist(String id) =>
      _startArtist(id, (actions) => actions.shuffle);

  void _startArtist(
    String id,
    _CollectionStart Function(LibraryActionControls actions) startOf,
  ) {
    final found = _find(id);
    if (found == null || !found.row.canPlay) return;
    final item = found.item;
    if (item is! ArtistItem) return;
    final isDownloadedOnly = state.isDownloadedOnly;
    unawaited(
      _runner.run(
        (actions) =>
            startOf(actions)(item.scope, downloadedOnly: isDownloadedOnly),
      ),
    );
  }

  @override
  Future<void> pressRefresh() async {
    if (state.canRefresh) await ref.read(sessionServiceProvider).syncLibrary();
  }

  @override
  void pressSettings() => _goTo(const OpenSettings());

  void _goTo(Destination page) => ref.read(effectsCommandsProvider).open(page);

  @override
  void retry() {
    if (state.moreStatus is ErrorStatus) {
      ref.read(libraryRowsProvider(_reading.query)).retry();
    }
  }

  @override
  void loadMore() {
    // The first rows have been asked for already.
    if (state.rows.isEmpty) return;
    ref.read(libraryRowsProvider(_reading.query)).loadMore();
  }

  /// The row [id] with its item; null when the shown list has no such row.
  ({LibraryRow row, LibraryItem item})? _find(String id) {
    final row = state.rows.where((row) => row.id == id).firstOrNull;
    final item = _reading.rows.items.where((item) => item.id == id).firstOrNull;
    return row == null || item == null ? null : (row: row, item: item);
  }

  /// Changes to [mode] with nothing picked.
  void _setMode(LibraryMode mode) {
    _mode = mode;
    _selection.clear(takesDownloaded: mode.takesDownloaded);
    ref.invalidateSelf();
  }

  @override
  void pressSelect() {
    if (_mode is PickMode) return;
    _setMode(_mode is SelectMode ? const BrowseMode() : const SelectMode());
  }

  @override
  void pressPlaySelected() => _startSelected(PickedStart.play);

  @override
  void pressPlaySelectedNext() => _startSelected(PickedStart.playNext);

  @override
  void pressAddSelectedToQueue() => _startSelected(PickedStart.addToQueue);

  void _startSelected(PickedStart start) {
    if (_mode is SelectMode) _picked.start(start, _filter);
  }

  @override
  void pressDeleteSelectedDownloads() {
    if (state.deleteDownloadsLabel != null) _picked.deleteDownloads();
  }

  @override
  void pressPickFilter() {
    if (_mode case final PickMode mode) {
      _mode = mode.withFilterSwitched();
      ref.invalidateSelf();
    }
  }

  /// Whether the page picks for [purpose], and what is picked now can be handed
  /// on.
  bool _canHandOn(PickPurpose purpose) =>
      _mode.isPickFor(purpose) &&
      state.offersPickAction &&
      _selection.summary(filter: _filter).trackCount != 0;

  @override
  void pressDownloadPicked() {
    if (_canHandOn(PickPurpose.download)) unawaited(_picked.download(_filter));
  }

  @override
  void pressDownloadPickedQuality() {
    if (_canHandOn(PickPurpose.download)) _picked.downloadInQuality(_filter);
  }

  @override
  void pressConvertPicked() {
    if (_canHandOn(PickPurpose.convert)) _picked.convert(_filter);
  }

  @override
  void pressCancelPick() {
    if (_mode is PickMode) _setMode(const BrowseMode());
  }

  @override
  void tapRow(String id) {
    final found = _find(id);
    if (found == null) return;
    if (_mode is! BrowseMode) {
      if (!_runner.busy) _selection.toggle(_reading.query.kind, found.item);
      return;
    }
    switch (found.item) {
      case ArtistItem(:final scope):
        _goTo(OpenArtist(scope));
      case AlbumItem(:final scope):
        _goTo(OpenAlbum(scope));
      case TrackItem(:final track):
        if (!found.row.canPlay) return;
        final query = _reading.query;
        unawaited(_runner.run((actions) => actions.playFrom(query, track)));
    }
  }

  @override
  void longPressRow(String id, Rect anchor) => _openRowMenu(id, anchor);

  @override
  void rightClickRow(String id, Rect anchor) => _openRowMenu(id, anchor);

  @override
  void pressRowMore(String id, Rect anchor) => _openRowMenu(id, anchor);

  void _openRowMenu(String id, Rect anchor) {
    if (_find(id)?.item.scope case final scope?) {
      final subject = LibraryItemSubject(
        scope,
        downloadedOnly: state.isDownloadedOnly,
      );
      _goTo(OpenItemMenu(subject, anchor));
    }
  }

  @override
  void pressRowAction(String id, ItemActionKind action) {
    final found = _find(id);
    if (found == null || !found.row.canPlay) return;
    final scope = found.item.scope;
    final isDownloadedOnly = state.isDownloadedOnly;
    if (action.enqueue case final enqueue?) {
      unawaited(
        _runner.run(
          (actions) =>
              enqueue(actions, scope, downloadedOnly: isDownloadedOnly),
        ),
      );
    }
  }

  @override
  void pressRowDownload(String id) {
    final found = _find(id);
    if (found case (row: LibraryTrackRow(offersDownload: true), :final item)) {
      unawaited(_runner.download(item.scope));
    }
  }
}

final libraryStateProvider = NotifierProvider<LibraryViewModel, LibraryState>(
  LibraryViewModel.new,
);

final libraryCommandsProvider = Provider<LibraryCommands>(
  (ref) => ref.watch(libraryStateProvider.notifier),
);
