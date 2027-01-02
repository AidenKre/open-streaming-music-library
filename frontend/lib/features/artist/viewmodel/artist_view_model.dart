import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/artist/viewmodel/artist_commands.dart';
import 'package:frontend/features/artist/viewmodel/artist_reading.dart';
import 'package:frontend/features/artist/viewmodel/artist_state.dart';
import 'package:frontend/features/artist/viewmodel/build_artist_state.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/session_service.dart';
import 'package:riverpod/riverpod.dart';

/// The page of one artist. It lives as long as the page is open on some tab.
class ArtistViewModel extends ViewModel<ArtistState> implements ArtistCommands {
  ArtistViewModel(this.artist);

  final ArtistScope artist;

  late final _runner = LibraryActionRunner(
    () => ref,
    onBusy: (_) => state = _currentState(),
  );
  late ArtistReading _reading;

  /// The section whose full list is shown; null for the overview.
  ArtistSection? _open;

  /// The orders chosen, by their section.
  final _sorts = <ArtistSection, LibrarySort>{};

  @override
  ArtistState build() {
    keepWhileOpen(ref, OpenArtist(artist));
    final section = _open;
    _reading = ref.watch(
      artistReadingProvider((
        artist: artist,
        open: section == null
            ? null
            : (section: section, sort: _sorts[section] ?? section.firstSort),
      )),
    );
    if (_reading.isGone) _open = null;
    return _currentState();
  }

  ArtistState _currentState() =>
      buildArtistState(_reading, isBusy: _runner.busy);

  @override
  void setSection(ArtistSection section) {
    if (state.header != null) _show(section);
  }

  void _show(ArtistSection? section) {
    _open = section;
    ref.invalidateSelf();
  }

  @override
  void setSort(LibrarySort sort) {
    final section = _open;
    if (section == null) return;
    if (section.sorts.every((option) => option.sort != sort)) return;
    _sorts[section] = sort;
    ref.invalidateSelf();
  }

  @override
  bool pressBack() {
    if (_open == null) return false;
    _show(null);
    return true;
  }

  @override
  void pressPlay() => _start(
    onArtist: (actions) => actions.play(artist),
    onList: (actions, list) => actions.playList(list),
  );

  @override
  void pressShuffle() => _start(
    onArtist: (actions) => actions.shuffle(artist),
    onList: (actions, list) => actions.shuffleList(list),
  );

  void _start({
    required Future<PlaybackOutcome> Function(LibraryActionControls) onArtist,
    required Future<PlaybackOutcome> Function(
      LibraryActionControls,
      PlayableList,
    )
    onList,
  }) {
    if (!state.canPlay) return;
    if (_openQuery case final query?) {
      unawaited(_runner.run((actions) => onList(actions, QueryList(query))));
    } else {
      unawaited(_runner.run(onArtist));
    }
  }

  /// The full list that is shown; null on the overview.
  ListQuery? get _openQuery => switch (_reading.open) {
    (:final section, sort: _) => _reading.lists[section]!.query,
    null => null,
  };

  @override
  void pressMore(Rect anchor) {
    if (state.header != null) _openMenu(artist, anchor);
  }

  void _goTo(Destination page) => ref.read(effectsCommandsProvider).open(page);

  void _openMenu(ItemScope scope, Rect anchor) =>
      _goTo(OpenItemMenu(LibraryItemSubject(scope), anchor));

  @override
  Future<void> pressRefresh() async {
    if (state.canRefresh) await ref.read(sessionServiceProvider).syncLibrary();
  }

  @override
  void pressSettings() => _goTo(const OpenSettings());

  @override
  void retry() {
    if (_reading.artist.hasError) {
      ref.invalidate(libraryArtistProvider(artist.artistId));
    }
    for (final (:query, :rows) in _reading.lists.values) {
      if (rows.failed) ref.read(libraryRowsProvider(query)).retry();
    }
  }

  @override
  void loadMore() {
    // The first rows have been asked for already.
    if (state.status != const ReadyStatus()) return;
    if (_openQuery case final query?) {
      ref.read(libraryRowsProvider(query)).loadMore();
    }
  }

  /// The item [id] of [section], or of any that is shown; null when there is
  /// none.
  LibraryItem? _find(String id, {ArtistSection? section}) {
    if (state.header == null) return null;
    return [
      for (final MapEntry(key: shown, value: list) in _reading.lists.entries)
        if (section == null || section == shown) ...list.rows.items,
    ].where((item) => item.id == id).firstOrNull;
  }

  bool _canPlay(LibraryItem item) =>
      _reading.albums[item.id]?.canPlay ??
      _reading.tracks[item.id]?.canPlay ??
      false;

  @override
  void pressAlbum(String id) {
    if (_find(id) case AlbumItem(:final scope)) _goTo(OpenAlbum(scope));
  }

  @override
  void pressPlayAlbum(String id) {
    final item = _find(id);
    if (item is! AlbumItem || !_canPlay(item)) return;
    final playback = ref.read(queuePlayerProvider).playback;
    if (_isPlaying(id) &&
        playback.processing != EngineProcessingState.completed) {
      unawaited(ref.read(queuePlayerProvider.notifier).resume());
    } else {
      unawaited(_runner.run((actions) => actions.play(item.scope)));
    }
  }

  @override
  void pressPauseAlbum(String id) {
    if (!_isPlaying(id) || !_reading.isPlaybackOn) return;
    unawaited(ref.read(queuePlayerProvider.notifier).pause());
  }

  /// Whether the current track is of the album [id], also while it is paused.
  bool _isPlaying(String id) => _reading.albums[id]?.isPlaying ?? false;

  @override
  void tapTrack(ArtistSection section, String id) {
    final item = _find(id, section: section);
    if (item is! TrackItem || !_canPlay(item)) return;
    final query = _reading.lists[section]!.query;
    unawaited(_runner.run((actions) => actions.playFrom(query, item.track)));
  }

  @override
  void longPressRow(String id, Rect anchor) => _openRowMenu(id, anchor);

  @override
  void rightClickRow(String id, Rect anchor) => _openRowMenu(id, anchor);

  @override
  void pressRowMore(String id, Rect anchor) => _openRowMenu(id, anchor);

  void _openRowMenu(String id, Rect anchor) {
    if (_find(id)?.scope case final scope?) _openMenu(scope, anchor);
  }

  @override
  void pressRowAction(String id, ItemActionKind action) {
    final item = _find(id);
    if (item == null || !_canPlay(item)) return;
    if (action.enqueue case final enqueue?) {
      unawaited(_runner.run((actions) => enqueue(actions, item.scope)));
    }
  }

  @override
  void pressRowDownload(String id) {
    final item = _find(id);
    if (item == null || !(_reading.tracks[id]?.offersDownload ?? false)) return;
    unawaited(_runner.download(item.scope));
  }
}

final artistStateProvider = NotifierProvider.autoDispose
    .family<ArtistViewModel, ArtistState, ArtistScope>(ArtistViewModel.new);

final artistCommandsProvider = Provider.autoDispose
    .family<ArtistCommands, ArtistScope>(
      (ref, artist) => ref.watch(artistStateProvider(artist).notifier),
    );
