import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/album/viewmodel/album_commands.dart';
import 'package:frontend/features/album/viewmodel/album_reading.dart';
import 'package:frontend/features/album/viewmodel/album_state.dart';
import 'package:frontend/features/album/viewmodel/build_album_state.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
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
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/library_refresh.dart';
import 'package:riverpod/riverpod.dart';

/// The page of one album. It lives as long as the page is open on some tab.
class AlbumViewModel extends ViewModel<AlbumState> implements AlbumCommands {
  AlbumViewModel(this.album);

  final AlbumScope album;

  late final _runner = LibraryActionRunner(() => ref, onBusy: (_) => _show());

  /// The page follows the library, and has nothing to read again.
  late final _refresh = LibraryRefresh(() => ref, onEnd: (_) {});
  late AlbumReading _reading;
  List<AlbumTrackRow> _shownRows = const [];
  bool _isSelecting = false;

  /// The selected tracks by their uuid, each as it was last read.
  final _picked = <String, TrackUI>{};

  /// All tracks of the album, followed in select mode while the page has not
  /// read them all: a selected one can stand in the part that is not read.
  ProviderSubscription<AsyncValue<List<TrackUI>>>? _members;

  /// How often the user has changed the selection.
  int _selectionChanges = 0;

  @override
  AlbumState build() {
    keepWhileOpen(ref, OpenAlbum(album));
    _reading = ref.watch(albumReadingProvider(album));
    // Each build ends what the one before has followed.
    _members = null;
    return _currentState();
  }

  AlbumState _currentState() {
    if (_reading.isGone) _isSelecting = false;
    _followPicked();
    final current = buildAlbumState(
      _reading,
      isBusy: _runner.busy,
      picked: _isSelecting ? _picked : null,
      shownRows: _shownRows,
    );
    _shownRows = current.rows;
    return current;
  }

  /// Has [_picked] as the library has it now, without what left the album.
  void _followPicked() {
    if (!_isSelecting) _picked.clear();
    final tracks = _reading.tracks;
    final isWhole = !tracks.hasMore && !tracks.failed;
    if (_isSelecting && !isWhole) {
      _members ??= ref.listen(albumMembersProvider(album), (_, _) => _show());
    } else {
      _members?.close();
      _members = null;
    }
    final members = switch (_members?.read()) {
      AsyncData(:final value) => value,
      _ => null,
    };
    final known = {
      for (final track in [...?members, ...tracks.items]) track.uuidId: track,
    };
    _picked.updateAll((id, track) => known[id] ?? track);
    if (isWhole || members != null) {
      _picked.removeWhere((id, _) => !known.containsKey(id));
    }
  }

  /// The album under the artist it has now, which a sync can change while the
  /// page is open.
  AlbumScope get _albumNow => _reading.summary.value?.scope ?? album;

  void _show() => state = _currentState();

  @override
  void pressPlay() => _start(PickedStart.play);

  @override
  void pressShuffle() {
    final AlbumState(:canPlay, :isSelecting) = state;
    if (!canPlay || isSelecting) return;
    final album = _albumNow;
    unawaited(_runner.run((actions) => actions.shuffle(album)));
  }

  @override
  void pressPlayNext() => _start(PickedStart.playNext);

  @override
  void pressAddToQueue() => _start(PickedStart.addToQueue);

  /// Starts the album or, in select mode, the selected tracks.
  void _start(PickedStart start) {
    if (state.selection case final selection?) {
      if (selection.canPlay) _startPicked(start);
      return;
    }
    if (!state.canPlay) return;
    final album = _albumNow;
    unawaited(
      _runner.run(
        (actions) => switch (start) {
          PickedStart.play => actions.play(album),
          PickedStart.playNext => actions.playNext(album),
          PickedStart.addToQueue => actions.addToQueue(album),
        },
      ),
    );
  }

  void _startPicked(PickedStart start) {
    final album = _albumNow;
    final changes = _selectionChanges;
    final selected = {..._picked.keys};
    final library = ref.read(browseRepositoryProvider);
    unawaited(
      _runner.run((actions) async {
        final outcome = await actions.startPicked(start, () async {
          final all = await library.getTracksForScope(album, offline: false);
          return [
            for (final track in all)
              if (selected.contains(track.uuidId)) track,
          ];
        });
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
    unawaited(
      _runner.askToDeleteDownloads(
        _albumNow,
        count: header.downloadedCount,
        isWanted: () => ref.mounted,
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
  void pressGetInfo() {
    if (state.header != null) _goTo(OpenGetInfo(_albumNow));
  }

  @override
  void pressMore(Rect anchor) {
    if (state.header != null) _openMenu(_albumNow, anchor);
  }

  void _goTo(Destination page) => ref.read(effectsCommandsProvider).open(page);

  void _openMenu(ItemScope scope, Rect anchor) =>
      _goTo(OpenItemMenu(LibraryItemSubject(scope), anchor));

  @override
  Future<void> pressRefresh() async {
    if (state.canRefresh) await _refresh.press();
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
      if (_picked.remove(id) == null) _picked[id] = found.track;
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
