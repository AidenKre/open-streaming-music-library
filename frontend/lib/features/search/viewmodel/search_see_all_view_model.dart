import 'dart:async';

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/search/viewmodel/build_search_state.dart';
import 'package:frontend/features/search/viewmodel/search_commands.dart';
import 'package:frontend/features/search/viewmodel/search_list_view_model.dart';
import 'package:frontend/features/search/viewmodel/search_reading.dart';
import 'package:frontend/features/search/viewmodel/search_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:riverpod/riverpod.dart';

/// A page with all matches, as `OpenSeeAll` opens it: [downloadedOnly] is where
/// its Downloaded filter starts, and [isFilteredByOffline] whether only being
/// offline turned that on.
typedef SearchSeeAllPage = ({
  SearchSeeAll search,
  bool downloadedOnly,
  bool isFilteredByOffline,
});

/// A See all page. It lives as long as it is open on some tab.
class SearchSeeAllViewModel extends SearchListViewModel<SearchSeeAllState>
    implements SearchSeeAllCommands {
  SearchSeeAllViewModel(this.page)
    : super(
        filters: BrowseFilters(
          downloaded: page.downloadedOnly,
          downloadedByOffline: page.isFilteredByOffline,
        ),
      );

  final SearchSeeAllPage page;

  /// Null until the page is built. One that is opened offline starts with the
  /// filter it was given: the user may have turned that off on Search.
  bool? _wasOffline;
  late SearchSeeAllReading _reading;

  @override
  SearchReading get reading => _reading.found;

  PlayableList get _wholeList =>
      QueryList(reading.lists.values.single.key.query);

  @override
  SearchSeeAllState build() {
    final (:search, :downloadedOnly, :isFilteredByOffline) = page;
    keepWhileOpen(
      ref,
      OpenSeeAll(
        search,
        downloadedOnly: downloadedOnly,
        isFilteredByOffline: isFilteredByOffline,
      ),
    );
    final isOffline = ref.watch(searchOfflineProvider);
    final filter = filterFor(
      wasOffline: _wasOffline ?? isOffline,
      isOffline: isOffline,
    );
    _wasOffline = isOffline;
    _reading = ref.watch(
      searchSeeAllReadingProvider((
        kind: search.media,
        text: search.query,
        filter: filter,
      )),
    );
    return currentState();
  }

  @override
  SearchSeeAllState currentState() =>
      buildSearchSeeAllState(_reading, isBusy: runner.busy);

  @override
  void pressPlayAll() {
    if (!state.canPlay) return;
    final list = _wholeList;
    unawaited(runner.run((actions) => actions.playList(list)));
  }

  @override
  void pressShuffleAll() {
    if (!state.canPlay) return;
    final list = _wholeList;
    unawaited(runner.run((actions) => actions.shuffleList(list)));
  }

  @override
  void loadMore() {
    // The first rows have been asked for already.
    if (state.rows.isEmpty) return;
    ref.read(searchRowsOf(reading.lists.values.single.key)).loadMore();
  }

  @override
  PlaybackStart startFrom(MediaKind kind, TrackUI track) {
    final query = reading.lists[kind]!.key.query;
    return (actions) => actions.playFrom(query, track);
  }
}

final searchSeeAllStateProvider = NotifierProvider.autoDispose
    .family<SearchSeeAllViewModel, SearchSeeAllState, SearchSeeAllPage>(
      SearchSeeAllViewModel.new,
    );

final searchSeeAllCommandsProvider = Provider.autoDispose
    .family<SearchSeeAllCommands, SearchSeeAllPage>(
      (ref, page) => ref.watch(searchSeeAllStateProvider(page).notifier),
    );
