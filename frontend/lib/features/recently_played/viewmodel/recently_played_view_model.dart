import 'dart:async';
import 'dart:developer' as developer;
import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/recently_played/viewmodel/build_recently_played_state.dart';
import 'package:frontend/features/recently_played/viewmodel/played_lists.dart';
import 'package:frontend/features/recently_played/viewmodel/recently_played_commands.dart';
import 'package:frontend/features/recently_played/viewmodel/recently_played_place.dart';
import 'package:frontend/features/recently_played/viewmodel/recently_played_reading.dart';
import 'package:frontend/features/recently_played/viewmodel/recently_played_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

/// The lists of what was played, for one place.
class RecentlyPlayedViewModel extends ViewModel<RecentlyPlayedState>
    implements RecentlyPlayedCommands {
  RecentlyPlayedViewModel(this.place);

  final RecentlyPlayedPlace place;

  late final _runner = LibraryActionRunner(
    () => ref,
    onBusy: (_) => state = _currentState(),
  );
  late RecentlyPlayedReading _reading;
  bool _isRefreshing = false;

  /// The last known answer to whether anything can play, and the filter it is
  /// for. It holds until that of new snapshots is known, so that Play does not
  /// go off for a moment with each of them.
  ({bool isDownloadedOnly, bool? canPlay})? _known;

  /// The list that Play was refused for, as a snapshot of it had expired.
  RecentlyPlayedList? _refused;

  PlayedLists get _lists => _reading.lists;

  @override
  RecentlyPlayedState build() {
    switch (place) {
      case RecentlyPlayedOnHome():
        keepForSession(ref);
      case RecentlyPlayedUnderSearch():
        break;
      case RecentlyPlayedPagePlace(:final destination):
        keepWhileOpen(ref, destination);
    }
    _reading = ref.watch(recentlyPlayedReadingProvider(place));
    final canPlay = _reading.canPlay;
    final isDownloadedOnly = _reading.isDownloadedOnly;
    if (canPlay != null || _known?.isDownloadedOnly != isDownloadedOnly) {
      _known = (isDownloadedOnly: isDownloadedOnly, canPlay: canPlay);
    }
    return _currentState();
  }

  RecentlyPlayedState _currentState() => buildRecentlyPlayedState(
    place,
    _reading,
    canPlay: _known?.canPlay,
    isBusy: _runner.busy,
  );

  @override
  void takeSnapshot() => _lists.renew();

  @override
  void setDownloadedOnly(bool value) {
    if (place is RecentlyPlayedSectionPlace) _lists.setDownloadedOnly(value);
  }

  @override
  void pressDownloaded() {
    if (place is! RecentlyPlayedPagePlace) return;
    _lists.setDownloadedOnly(!_lists.isDownloadedOnly);
  }

  @override
  void pressRefresh() {
    if (state.canRefresh && !_isRefreshing) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    _isRefreshing = true;
    try {
      // A sync that runs already can have missed what the user waits for.
      await ref.read(trackSyncProvider.notifier).syncFreshForUserAction();
    } catch (error) {
      // The sync line tells of a sync that began and failed. The new snapshots
      // below are taken either way.
      developer.log(
        'Library sync ended with ${error.runtimeType}',
        name: 'RecentlyPlayedViewModel',
      );
    }
    _isRefreshing = false;
    if (ref.mounted) takeSnapshot();
  }

  void _goTo(Destination page) => ref.read(effectsCommandsProvider).open(page);

  @override
  void pressSettings() => _goTo(const OpenSettings());

  @override
  void pressPlay() =>
      unawaited(_startAll((actions, list) => actions.playList(list)));

  @override
  void pressShuffle() =>
      unawaited(_startAll((actions, list) => actions.shuffleList(list)));

  Future<void> _startAll(
    Future<PlaybackOutcome> Function(LibraryActionControls, PlayableList) start,
  ) async {
    final list = _reading.playable;
    if (!state.canPlay || list == null || _isRefused(list)) return;
    final outcome = await _runner.run((actions) => start(actions, list));
    if (outcome is! RejectedExpiredSnapshot || !ref.mounted) return;
    _refused = list;
    takeSnapshot();
  }

  /// Whether [list] still has a snapshot of the refused one. The new ones of a
  /// page come in one by one.
  bool _isRefused(RecentlyPlayedList list) => list.snapshots.any(
    (shown) => _refused?.snapshots.any((old) => identical(old, shown)) ?? false,
  );

  @override
  void pressSeeAll(MediaKind kind) {
    if (!place.kinds.contains(kind)) return;
    final downloadedOnly = _lists.wantsDownloadedOnly;
    final RecentlyPlayedPagePlace? next = switch (place) {
      RecentlyPlayedSectionPlace() => RecentlyPlayedOverview(
        downloadedOnly: downloadedOnly,
      ),
      RecentlyPlayedOverview() => RecentlyPlayedFullList(
        kind,
        downloadedOnly: downloadedOnly,
      ),
      RecentlyPlayedFullList() => null,
    };
    if (next != null) _goTo(next.destination);
  }

  @override
  void retry() => _lists.retry();

  @override
  void loadMore() {
    switch (place) {
      case RecentlyPlayedOverview():
        break;
      case RecentlyPlayedSectionPlace() || RecentlyPlayedFullList():
        _lists[place.kinds.single].loadMore();
    }
  }

  /// The shown row [id] of the list of [kind] with its item; null when it has
  /// no such row.
  ({LibraryRow row, LibraryItem item})? _find(MediaKind kind, String id) {
    final row = state.lists
        .where((list) => list.kind == kind)
        .expand((list) => list.rows)
        .where((played) => played.item.id == id)
        .firstOrNull
        ?.item;
    final item = _reading.pages[kind]?.items
        ?.where((played) => played.item.id == id)
        .firstOrNull
        ?.item;
    return row == null || item == null ? null : (row: row, item: item);
  }

  @override
  void tapRow(MediaKind kind, String id) {
    final found = _find(kind, id);
    if (found == null) return;
    switch (found.item) {
      case ArtistItem(:final scope):
        _goTo(OpenArtist(scope));
      case AlbumItem(:final scope):
        _goTo(OpenAlbum(scope));
      case TrackItem(:final track):
        if (!found.row.canPlay) return;
        unawaited(_runner.run((actions) => actions.playRecentTrack(track)));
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
    if (_find(kind, id)?.item.scope case final scope?) {
      final subject = LibraryItemSubject(
        scope,
        downloadedOnly: state.isDownloadedOnly,
      );
      _goTo(OpenItemMenu(subject, anchor));
    }
  }

  @override
  void pressRowAction(MediaKind kind, String id, ItemActionKind action) {
    final found = _find(kind, id);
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
}

final recentlyPlayedStateProvider = NotifierProvider.autoDispose
    .family<RecentlyPlayedViewModel, RecentlyPlayedState, RecentlyPlayedPlace>(
      RecentlyPlayedViewModel.new,
    );

final recentlyPlayedCommandsProvider = Provider.autoDispose
    .family<RecentlyPlayedCommands, RecentlyPlayedPlace>(
      (ref, place) => ref.watch(recentlyPlayedStateProvider(place).notifier),
    );
