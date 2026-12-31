import 'dart:async';

import 'package:frontend/features/home/viewmodel/build_home_state.dart';
import 'package:frontend/features/home/viewmodel/home_commands.dart';
import 'package:frontend/features/home/viewmodel/home_reading.dart';
import 'package:frontend/features/home/viewmodel/home_state.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/features/suggestions/suggestions_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_refresh.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:riverpod/riverpod.dart';

/// Home. It lives as long as the session.
class HomeViewModel extends ViewModel<HomeState> implements HomeCommands {
  late final _runner = LibraryActionRunner(
    () => ref,
    onBusy: (_) => state = _currentState(),
  );
  late final _refresh = LibraryRefresh(() => ref, onEnd: (_) => _retake());
  late HomeReading _reading;
  BrowseFilters _filters = const BrowseFilters();
  bool _wasOffline = false;

  /// The filter the sections have; theirs starts off.
  bool _handedOn = false;
  bool _isShufflingLibrary = false;

  /// Null until it is first said.
  bool? _isVisible;

  RecentlyPlayedCommands get _played =>
      ref.read(recentlyPlayedCommandsProvider(const RecentlyPlayedOnHome()));

  SuggestionsCommands get _suggestions => ref.read(suggestionsCommandsProvider);

  @override
  HomeState build() {
    _reading = ref.watch(homeReadingProvider);
    _filters = _filters.withConnection(
      wasOffline: _wasOffline,
      isOffline: _reading.isOffline,
    );
    _wasOffline = _reading.isOffline;
    // A provider may not be changed while another is built.
    if (_filters.downloaded != _handedOn) scheduleMicrotask(_handOn);
    return _currentState();
  }

  HomeState _currentState() => buildHomeState(
    _reading,
    isDownloadedOnly: _filters.downloaded,
    isShufflingLibrary: _isShufflingLibrary && _runner.busy,
  );

  void _handOn() {
    if (!ref.mounted || _filters.downloaded == _handedOn) return;
    final value = _handedOn = _filters.downloaded;
    _played.setDownloadedOnly(value);
    ref.read(recentlyAddedSectionCommandsProvider).setDownloadedOnly(value);
    _suggestions.setDownloadedOnly(value);
  }

  void _setDownloaded(bool value) {
    _filters = _filters.userSetDownloaded(value);
    ref.invalidateSelf();
    _handOn();
  }

  void _goTo(Destination page) => ref.read(effectsCommandsProvider).open(page);

  @override
  void pressSearch() => _goTo(const OpenSearch());

  @override
  void pressSettings() => _goTo(const OpenSettings());

  @override
  void pressShortcut(HomeShortcut shortcut) => _goTo(shortcut.destination);

  @override
  void pressDownloadedChip() => _setDownloaded(!_filters.downloaded);

  @override
  void pressRecentlyAdded() =>
      _goTo(OpenRecentlyAdded(downloadedOnly: _filters.downloaded));

  @override
  void pressShuffleLibrary() {
    final shuffle = state.shuffleLibrary;
    if (shuffle == null || shuffle.offReason != null || _runner.busy) return;
    _isShufflingLibrary = true;
    unawaited(
      _runner
          .run((actions) => actions.shuffleList(wholeLibrary))
          .whenComplete(() => _isShufflingLibrary = false),
    );
  }

  @override
  void pressRefresh() {
    if (state.canRefresh) unawaited(_refresh.press());
  }

  /// Has the sections read what a sync does not bring by itself.
  void _retake() {
    _played.takeSnapshot();
    _suggestions.takeNewPicks();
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
        _goTo(const OpenLibrary(downloadedOnly: true));
      case PageAction.shuffleDownloaded:
        _shuffle(downloadedLibrary);
      case PageAction.retrySync:
        pressRefresh();
    }
  }

  void _shuffle(PlayableList list) =>
      unawaited(_runner.run((actions) => actions.shuffleList(list)));

  @override
  void setHomeVisible(bool visible) {
    if (visible == _isVisible) return;
    _isVisible = visible;
    _suggestions.setHomeVisible(visible);
    if (visible) _played.takeSnapshot();
  }
}

final homeStateProvider = NotifierProvider<HomeViewModel, HomeState>(
  HomeViewModel.new,
);

final homeCommandsProvider = Provider<HomeCommands>(
  (ref) => ref.watch(homeStateProvider.notifier),
);
