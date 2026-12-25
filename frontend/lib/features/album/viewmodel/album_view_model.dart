import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/album/viewmodel/album_commands.dart';
import 'package:frontend/features/album/viewmodel/album_reading.dart';
import 'package:frontend/features/album/viewmodel/album_state.dart';
import 'package:frontend/features/album/viewmodel/build_album_state.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/session_service.dart';
import 'package:riverpod/riverpod.dart';

typedef _ScopeAction =
    Future<PlaybackOutcome> Function(
      LibraryActionControls actions,
      LibraryScope scope,
    );

/// The page of one album. It lives as long as the page is open on some tab.
class AlbumViewModel extends ViewModel<AlbumState> implements AlbumCommands {
  AlbumViewModel(this.album);

  final AlbumScope album;

  late final _runner = LibraryActionRunner(() => ref, onBusy: (_) => _show());
  late AlbumReading _reading;
  List<AlbumTrackRow> _shownRows = const [];
  bool _isSelecting = false;
  final _selected = <String>{};

  /// How often the user has changed the selection.
  int _selectionChanges = 0;

  @override
  AlbumState build() {
    keepWhileOpen(ref, OpenAlbum(album));
    _reading = ref.watch(albumReadingProvider(album));
    return _currentState();
  }

  AlbumState _currentState() {
    if (_reading.isGone) _isSelecting = false;
    if (!_isSelecting) _selected.clear();
    final tracks = _reading.tracks;
    // A selected track may stand in the part that is not read.
    if (!tracks.hasMore && !tracks.failed) {
      _selected.retainAll({for (final track in tracks.items) track.uuidId});
    }
    final current = buildAlbumState(
      _reading,
      isBusy: _runner.busy,
      isSelecting: _isSelecting,
      selected: _selected,
      shownRows: _shownRows,
    );
    _shownRows = current.rows;
    return current;
  }

  /// The album under the artist it has now, which a sync can change while the
  /// page is open.
  AlbumScope get _albumNow => _reading.summary.value?.scope ?? album;

  void _show() => state = _currentState();

  @override
  void pressPlay() => _start((actions, scope) => actions.play(scope));

  @override
  void pressShuffle() {
    if (state.isSelecting) return;
    _start((actions, _) => actions.shuffle(_albumNow));
  }

  @override
  void pressPlayNext() => _start((actions, scope) => actions.playNext(scope));

  @override
  void pressAddToQueue() =>
      _start((actions, scope) => actions.addToQueue(scope));

  /// Runs [action] on the album or, in select mode, on the selected tracks.
  void _start(_ScopeAction action) {
    final AlbumState(:canPlay, :isSelecting) = state;
    if (!canPlay) return;
    final album = _albumNow;
    if (!isSelecting) {
      unawaited(_runner.run((actions) => action(actions, album)));
      return;
    }
    if (_selected.isEmpty) return;
    final changes = _selectionChanges;
    final selected = {..._selected};
    final library = ref.read(browseRepositoryProvider);
    unawaited(
      _runner.run((actions) async {
        final all = await library.getTracksForScope(album, offline: false);
        final tracks = [
          for (final track in all)
            if (selected.contains(track.uuidId)) track,
        ];
        if (tracks.isEmpty) return const RejectedEmpty();
        final outcome = await action(actions, TracksScope(tracks));
        final isUnchanged = ref.mounted && changes == _selectionChanges;
        if (outcome is Accepted && isUnchanged) _setSelecting(false);
        return outcome;
      }),
    );
  }

  void _setSelecting(bool isSelecting) {
    _isSelecting = isSelecting;
    _show();
  }

  @override
  void pressDownload() {
    if (state.offersDownload) unawaited(_runner.download(_albumNow));
  }

  @override
  void pressDeleteDownloads() {
    final AlbumState(:header, :offersDeleteDownloads, :isBusy) = state;
    if (header == null || !offersDeleteDownloads || isBusy) return;
    final album = _albumNow;
    ref
        .read(promptCommandsProvider)
        .publish(
          deleteDownloadsPrompt(
            header.downloadedCount,
            unfinished: ref.read(unfinishedDownloadsProvider(album)),
            onConfirm: () => unawaited(_runner.deleteDownloads(album)),
            onCancel: () {},
          ),
        );
  }

  @override
  void pressSelect() {
    if (state.header == null) return;
    _selectionChanges++;
    _setSelecting(!_isSelecting);
  }

  @override
  void pressArtist() {
    if (state.header != null) _goTo(OpenArtist(_albumNow.artist));
  }

  @override
  void pressMore(Rect anchor) {
    if (state.header != null) _openMenu(_albumNow, anchor);
  }

  void _goTo(Destination page) => ref.read(effectsCommandsProvider).open(page);

  void _openMenu(LibraryScope scope, Rect anchor) =>
      _goTo(OpenItemMenu(LibraryItemSubject(scope), anchor));

  @override
  void pressRefresh() {
    if (!state.canRefresh) return;
    unawaited(ref.read(sessionServiceProvider).syncLibrary());
  }

  @override
  void pressSettings() => _goTo(const OpenSettings());

  @override
  void retry() {
    if (_reading.summary.hasError) ref.invalidate(albumSummaryProvider(album));
    if (_reading.tracks.failed) ref.read(albumTracksProvider(album)).retry();
  }

  @override
  void loadMore() => ref.read(albumTracksProvider(album)).loadMore();

  /// The row [id] with its track; null when the page has no such row.
  ({AlbumTrackRow row, TrackUI track})? _find(String id) {
    final row = state.rows.where((row) => row.id == id).firstOrNull;
    final track = _reading.tracks.items
        .where((track) => track.uuidId == id)
        .firstOrNull;
    return row == null || track == null ? null : (row: row, track: track);
  }

  @override
  void tapRow(String id) {
    final found = _find(id);
    if (found == null) return;
    if (_isSelecting) {
      _selectionChanges++;
      if (!_selected.remove(id)) _selected.add(id);
      _show();
    } else if (found.row.canPlay) {
      unawaited(
        _runner.run(
          (actions) =>
              actions.playFrom(ListQuery.album(_albumNow), found.track),
        ),
      );
    }
  }

  @override
  void longPressRow(String id, Rect anchor) => _openRowMenu(id, anchor);

  @override
  void rightClickRow(String id, Rect anchor) => _openRowMenu(id, anchor);

  @override
  void pressRowMore(String id, Rect anchor) => _openRowMenu(id, anchor);

  void _openRowMenu(String id, Rect anchor) {
    if (_find(id)?.track case final track?) {
      _openMenu(TrackScope(track), anchor);
    }
  }

  @override
  void pressRowAction(String id, ItemActionKind action) {
    final found = _find(id);
    if (found == null || !found.row.canPlay) return;
    final scope = TrackScope(found.track);
    if (action.enqueue case final enqueue?) {
      unawaited(_runner.run((actions) => enqueue(actions, scope)));
    }
  }

  @override
  void pressRowDownload(String id) {
    final found = _find(id);
    if (found == null || !found.row.offersDownload) return;
    unawaited(_runner.download(TrackScope(found.track)));
  }
}

final albumStateProvider = NotifierProvider.autoDispose
    .family<AlbumViewModel, AlbumState, AlbumScope>(AlbumViewModel.new);

final albumCommandsProvider = Provider.autoDispose
    .family<AlbumCommands, AlbumScope>(
      (ref, album) => ref.watch(albumStateProvider(album).notifier),
    );
