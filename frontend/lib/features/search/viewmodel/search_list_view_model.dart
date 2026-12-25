import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart' show protected;
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/search/viewmodel/build_search_state.dart';
import 'package:frontend/features/search/viewmodel/search_commands.dart';
import 'package:frontend/features/search/viewmodel/search_reading.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/library_refresh.dart';
import 'package:frontend/services/library_shuffle.dart';

/// What the Search page and its See all pages have in common: a Downloaded
/// filter of their own, the refresh, the cards and the rows.
abstract class SearchListViewModel<S> extends ViewModel<S>
    implements SearchListCommands {
  SearchListViewModel({BrowseFilters filters = const BrowseFilters()})
    : _filters = filters;

  @protected
  late final runner = LibraryActionRunner(
    () => ref,
    onBusy: (_) => state = currentState(),
  );
  late final _refresh = LibraryRefresh(() => ref, onEnd: (_) => _readAgain());

  /// As the last [filterFor] or press left them.
  @protected
  BrowseFilters get filters => _filters;
  BrowseFilters _filters;

  /// What is shown, as the last `build` read it.
  @protected
  SearchReading get reading;

  @protected
  S currentState();

  /// Plays from the shown [track] of [list] on.
  @protected
  Future<PlaybackOutcome> playFrom(
    LibraryActionControls actions,
    SearchListReading list,
    TrackUI track,
  );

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
  void pressRefresh() {
    if (!reading.isOffline) unawaited(_refresh.press());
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

  @protected
  void goTo(Destination page) => ref.read(effectsCommandsProvider).open(page);

  @override
  void pressSettings() => goTo(const OpenSettings());

  @override
  void pressAction(PageAction action) {
    final offered = switch (searchStatus(reading)) {
      EmptyStatus(:final actions) || ErrorStatus(:final actions) => actions,
      LoadingStatus() || ReadyStatus() => const <PageAction>[],
    };
    if (!offered.contains(action)) return;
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
        pressRefresh();
    }
  }

  /// The item [id] in the shown list of [kind]; null when there is none.
  LibraryItem? _find(MediaKind kind, String id) => reading
      .lists[kind]
      ?.rows
      .items
      .where((item) => item.id == id)
      .firstOrNull;

  bool _canPlay(MediaKind kind, LibraryItem item) =>
      reading.lists[kind]?.collections[item.id]?.canPlay ??
      reading.tracks[item.id]?.canPlay ??
      false;

  @override
  void tapRow(MediaKind kind, String id) {
    final item = _find(kind, id);
    switch (item) {
      case null:
        return;
      case ArtistItem(:final scope):
        goTo(OpenArtist(scope));
      case AlbumItem(:final scope):
        goTo(OpenAlbum(scope));
      case TrackItem(:final track):
        if (!_canPlay(kind, item)) return;
        final list = reading.lists[kind]!;
        unawaited(runner.run((actions) => playFrom(actions, list, track)));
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
        downloadedOnly: reading.isDownloadedOnly,
      );
      goTo(OpenItemMenu(subject, anchor));
    }
  }

  @override
  void pressRowAction(MediaKind kind, String id, ItemActionKind action) {
    final item = _find(kind, id);
    if (item == null || !_canPlay(kind, item)) return;
    final isDownloadedOnly = reading.isDownloadedOnly;
    if (action.enqueue case final enqueue?) {
      unawaited(
        runner.run(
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
    if (reading.tracks[id]?.offersDownload ?? false) {
      unawaited(runner.download(item.scope));
    }
  }
}
