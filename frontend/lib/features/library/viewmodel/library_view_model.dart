import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/library/viewmodel/build_library_state.dart';
import 'package:frontend/features/library/viewmodel/library_commands.dart';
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

/// The Library page. It is the first page of its tab, so it lives as long as
/// the session: the tab, the orders, the search text, the filter, the picks
/// and the rows stay while another page is shown.
class LibraryViewModel extends ViewModel<LibraryState>
    implements LibraryCommands {
  late final _runner = LibraryActionRunner(() => ref, onBusy: _onBusy);
  late LibraryReading _reading;
  MediaKind _tab = MediaKind.artists;

  /// The orders chosen, by their tab.
  final _sorts = <MediaKind, LibrarySort>{};

  BrowseFilters _filters = const BrowseFilters();
  bool _wasOffline = false;
  bool _isShufflingLibrary = false;
  bool _isSelecting = false;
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
        filter: LibraryFilter.ofDownloadedOnly(_filters.downloaded),
      ),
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
    isSelecting: _isSelecting,
    selection: _selection,
  );

  void _onBusy(bool busy) => state = _currentState();

  @override
  void openWith(OpenLibrary library) => throw UnimplementedError();

  @override
  void pressAction(PageAction action) => throw UnimplementedError();

  @override
  void pressPickFilter() => throw UnimplementedError();

  @override
  void pressDownloadPicked() => throw UnimplementedError();

  @override
  void pressDownloadPickedQuality() => throw UnimplementedError();

  @override
  void pressConvertPicked() => throw UnimplementedError();

  @override
  void pressCancelPick() => throw UnimplementedError();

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
    final isOn = state.isDownloadedOnly;
    _filters = _filters.userSetDownloaded(!isOn);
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
  void pressPlayArtist(String id) => _startArtist(
    id,
    (actions, artist, {required downloadedOnly}) =>
        actions.play(artist, downloadedOnly: downloadedOnly),
  );

  @override
  void pressShuffleArtist(String id) => _startArtist(
    id,
    (actions, artist, {required downloadedOnly}) =>
        actions.shuffle(artist, downloadedOnly: downloadedOnly),
  );

  void _startArtist(
    String id,
    Future<PlaybackOutcome> Function(
      LibraryActionControls actions,
      ArtistScope artist, {
      required bool downloadedOnly,
    })
    action,
  ) {
    final found = _find(id);
    if (found == null || !found.row.canPlay) return;
    final item = found.item;
    if (item is! ArtistItem) return;
    final isDownloadedOnly = state.isDownloadedOnly;
    unawaited(
      _runner.run(
        (actions) =>
            action(actions, item.scope, downloadedOnly: isDownloadedOnly),
      ),
    );
  }

  @override
  void pressRefresh() {
    if (!state.canRefresh) return;
    unawaited(ref.read(sessionServiceProvider).syncLibrary());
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

  @override
  void pressSelect() => _setSelecting(!_isSelecting);

  void _setSelecting(bool isSelecting) {
    _isSelecting = isSelecting;
    _selection.clear();
    if (ref.mounted) state = _currentState();
  }

  /// Ends select mode, unless the user has changed the picks since [revision].
  void _endSelecting(int revision) {
    if (revision == _selection.revision) _setSelecting(false);
  }

  @override
  void pressPlaySelected() => _startSelected(PickedStart.play);

  @override
  void pressPlaySelectedNext() => _startSelected(PickedStart.playNext);

  @override
  void pressAddSelectedToQueue() => _startSelected(PickedStart.addToQueue);

  void _startSelected(PickedStart start) {
    if (_selection.isEmpty) return;
    final revision = _selection.revision;
    final readTracks = _selection.trackReader(filter: state.filter);
    unawaited(
      _runner.run((actions) async {
        // Not only the downloaded ones: a track picked before the filter was
        // turned on counts too.
        final outcome = await actions.startPicked(start, readTracks);
        if (outcome is Accepted) _endSelecting(revision);
        return outcome;
      }),
    );
  }

  @override
  void pressDeleteSelectedDownloads() {
    if (state.deleteDownloadsLabel == null) return;
    final revision = _selection.revision;
    unawaited(
      _runner.askToDeletePicked(
        _selection.trackReader(filter: LibraryFilter.downloaded),
        isWanted: () => ref.mounted && revision == _selection.revision,
        onDeleted: () => _endSelecting(revision),
      ),
    );
  }

  @override
  void tapRow(String id) {
    final found = _find(id);
    if (found == null) return;
    if (_isSelecting) {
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
