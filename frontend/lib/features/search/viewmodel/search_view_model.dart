import 'package:frontend/features/search/viewmodel/build_search_state.dart';
import 'package:frontend/features/search/viewmodel/search_commands.dart';
import 'package:frontend/features/search/viewmodel/search_list_view_model.dart';
import 'package:frontend/features/search/viewmodel/search_reading.dart';
import 'package:frontend/features/search/viewmodel/search_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/search_text.dart';
import 'package:riverpod/riverpod.dart';

/// The Search page. It is the first page of its tab, so it lives as long as the
/// session: the text, the filter and the rows stay while another page is shown.
class SearchViewModel extends SearchListViewModel<SearchState>
    implements SearchCommands {
  bool _wasOffline = false;

  @override
  late SearchReading reading;

  @override
  SearchState build() {
    final isOffline = ref.watch(offlineModeProvider);
    final filter = filterFor(wasOffline: _wasOffline, isOffline: isOffline);
    _wasOffline = isOffline;
    reading = watchSearchReading(
      ref,
      text: ref.watch(searchTextProvider).text,
      filter: filter,
      kinds: MediaKind.values,
      hasOnlyFirstRows: true,
    );
    return currentState();
  }

  @override
  SearchState currentState() => buildSearchState(reading, isBusy: runner.busy);

  SearchText get _searchText => ref.read(searchTextProvider);

  @override
  void changeSearchText(String text) => _searchText.change(text);

  @override
  void submitSearchText(String text) => _searchText.submit(text);

  @override
  void clearSearchText() => _searchText.clear();

  @override
  void pressSeeAll(MediaKind kind) {
    final offers = state.sections.any(
      (section) => section.kind == kind && section.offersSeeAll,
    );
    if (!offers) return;
    goTo(
      OpenSeeAll(
        SearchSeeAll(kind, query: state.searchText),
        downloadedOnly: filters.downloaded,
        isFilteredByOffline: filters.downloadedByOffline,
      ),
    );
  }

  @override
  Future<PlaybackOutcome> playFrom(
    LibraryActionControls actions,
    SearchListReading list,
    TrackUI track,
  ) {
    final tracks = [
      for (final item in list.rows.items)
        if (item case TrackItem(:final track)) track,
    ];
    return actions.playFromList(
      tracks,
      tracks.indexOf(track),
      source: searchQueueSource,
    );
  }
}

final searchStateProvider = NotifierProvider<SearchViewModel, SearchState>(
  SearchViewModel.new,
);

final searchCommandsProvider = Provider<SearchCommands>(
  (ref) => ref.watch(searchStateProvider.notifier),
);
