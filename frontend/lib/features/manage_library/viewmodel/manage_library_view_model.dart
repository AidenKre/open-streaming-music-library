import 'package:frontend/features/manage_library/viewmodel/build_manage_library_state.dart';
import 'package:frontend/features/manage_library/viewmodel/manage_library_commands.dart';
import 'package:frontend/features/manage_library/viewmodel/manage_library_reading.dart';
import 'package:frontend/features/manage_library/viewmodel/manage_library_state.dart';
import 'package:frontend/features/manage_library/viewmodel/track_picks.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/search_text.dart';
import 'package:riverpod/riverpod.dart';

/// The Manage library page.
class ManageLibraryViewModel extends ViewModel<ManageLibraryState>
    implements ManageLibraryCommands {
  LibrarySort _sort = LibrarySort.title;
  late ListQuery _query;
  late ManageLibraryReading _reading;
  late TrackPicks _picks;

  @override
  ManageLibraryState build() {
    keepWhileOpen(ref, const OpenManageLibrary());
    _query = ListQuery(
      kind: MediaKind.tracks,
      sort: _sort,
      searchText: ref.watch(manageLibrarySearchTextProvider).text,
    );
    _reading = ref.watch(manageLibraryReadingProvider(_query));
    _picks = ref.watch(trackPicksProvider);
    return buildManageLibraryState(_reading, query: _query, picks: _picks);
  }

  @override
  void chooseSort(LibrarySort sort) {
    if (state.sorts.every((option) => option.sort != sort)) return;
    _sort = sort;
    ref.invalidateSelf();
  }

  SearchText get _searchText => ref.read(manageLibrarySearchTextProvider);

  @override
  void changeSearchText(String text) => _searchText.change(text);

  @override
  void submitSearchText(String text) => _searchText.submit(text);

  @override
  void clearSearchText() => _searchText.clear();

  @override
  void loadMore() => ref.read(libraryRowsProvider(_query)).loadMore();

  @override
  void pressTryAgain() {
    final window = ref.read(libraryRowsProvider(_query));
    if (window.failed) window.retry();
  }

  @override
  void tapRow(String id) {
    final track = tracksAmong(
      _reading.rows.items,
    ).where((track) => track.uuidId == id).firstOrNull;
    if (track != null) _picks.toggle(track);
  }

  @override
  void clearSelection() => _picks.clear();

  @override
  void pressReviewDeletion() {
    if (!canReviewDeletion(_reading, _picks)) return;
    _open(
      OpenDeletionReview(
        DeletionRequest(
          _picks.selection.entries,
          onSelectionChanged: _takeOver,
        ),
      ),
    );
  }

  void _takeOver(TrackSelection reviewed) {
    // The review can still be open when the page has closed.
    if (ref.mounted) _picks.takeOver(reviewed);
  }

  @override
  void pressDeletions() => _open(const OpenDeletionJobs());

  void _open(Destination page) => ref.read(effectsCommandsProvider).open(page);

  @override
  void pressCheckAgain() {
    if (canCheckAgain(_reading)) ref.invalidate(appInfoProvider);
  }
}

final manageLibraryStateProvider =
    NotifierProvider.autoDispose<ManageLibraryViewModel, ManageLibraryState>(
      ManageLibraryViewModel.new,
    );

final manageLibraryCommandsProvider =
    Provider.autoDispose<ManageLibraryCommands>(
      (ref) => ref.watch(manageLibraryStateProvider.notifier),
    );
