import 'dart:async';

import 'package:flutter/foundation.dart' show protected;
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/search/viewmodel/build_search_state.dart';
import 'package:frontend/features/search/viewmodel/search_commands.dart';
import 'package:frontend/features/search/viewmodel/search_reading.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/services/library_refresh.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/track_marks.dart';

/// What the Search page and its See all pages have in common: a Downloaded
/// filter of their own, the refresh, the cards and the rows.
abstract class SearchListViewModel<S> extends ViewModel<S>
    with LibraryRowPresses<S>
    implements SearchListCommands {
  SearchListViewModel({BrowseFilters filters = const BrowseFilters()})
    : _filters = filters;

  late final _refresh = LibraryRefresh(() => ref, onEnd: (_) => _readAgain());

  /// As the last [filterFor] or press left them.
  @protected
  BrowseFilters get filters => _filters;
  BrowseFilters _filters;

  /// What is shown, as the last `build` read it.
  @protected
  SearchReading get reading;

  /// The filter now that the connection, last seen [wasOffline], is
  /// [isOffline].
  @protected
  LibraryFilter filterFor({required bool wasOffline, required bool isOffline}) {
    _filters = _filters.withConnection(
      wasOffline: wasOffline,
      isOffline: isOffline,
    );
    return LibraryFilter.ofDownloadedOnly(_filters.downloaded);
  }

  @override
  void pressDownloaded() => _setDownloaded(!_filters.downloaded);

  void _setDownloaded(bool value) {
    _filters = _filters.userSetDownloaded(value);
    ref.invalidateSelf();
  }

  @override
  Future<void> pressRefresh() async {
    if (!reading.isOffline) await _refresh.press();
  }

  void _readAgain() {
    for (final list in reading.lists.values) {
      ref.read(searchRowsOf(list.key)).retry();
    }
  }

  @override
  void retry() {
    for (final list in reading.lists.values) {
      if (list.rows.failed) ref.read(searchRowsOf(list.key)).retry();
    }
  }

  @override
  void pressSettings() => goTo(const OpenSettings());

  @override
  void pressAction(PageAction action) {
    if (!searchStatus(reading).actions.contains(action)) return;
    switch (action) {
      case PageAction.uploadFiles:
        goTo(const OpenUploads());
      case PageAction.browseServer:
        _setDownloaded(false);
      case PageAction.playOffline:
        _setDownloaded(true);
      case PageAction.shuffleDownloaded:
        unawaited(
          runner.run((actions) => actions.shuffleList(downloadedLibrary)),
        );
      case PageAction.retrySync:
        unawaited(pressRefresh());
    }
  }

  @override
  bool get isDownloadedOnly => reading.isDownloadedOnly;

  @override
  Map<String, TrackMarks> get trackMarks => reading.tracks;

  @override
  RowsOfKind? rowsOf(MediaKind kind) => switch (reading.lists[kind]) {
    null => null,
    final list => (items: list.rows.items, collections: list.collections),
  };
}
