import 'dart:async';

import 'package:frontend/api/gated_send.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/features/duplicates/viewmodel/build_duplicates_state.dart';
import 'package:frontend/features/duplicates/viewmodel/duplicates_commands.dart';
import 'package:frontend/features/duplicates/viewmodel/duplicates_listing.dart';
import 'package:frontend/features/duplicates/viewmodel/duplicates_reading.dart';
import 'package:frontend/features/duplicates/viewmodel/duplicates_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/page_arrivals.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/duplicates/duplicates_decisions.dart';
import 'package:frontend/services/library_refresh.dart';
import 'package:frontend/services/library_tools_pages.dart';
import 'package:riverpod/riverpod.dart';

/// The Possible duplicates page. It lives as long as the page is open on some
/// tab.
class DuplicatesViewModel extends ViewModel<DuplicatesState>
    implements DuplicatesCommands {
  late final _refresh = LibraryRefresh(() => ref, onEnd: _onRefreshed);
  late final _reload = ReloadWhenVerified(
    whenVerified: () => ref.read(duplicatePairsApiProvider).whenVerified(),
    onVerified: _onVerified,
  );

  DuplicatesReading? _lastReading;
  DuplicatesReading get _reading => _lastReading!;

  SummaryReading _summary = (summary: null, decisions: const {}, error: null);

  /// Only the newest read of the summary counts, and so of the list.
  int _summaryReads = 0;
  int _listReads = 0;

  /// Whether the last summary came while a decision was being sent, so that it
  /// is not known whether that is counted in it.
  bool _owesSummary = false;

  DuplicatePairStatus _filter = DuplicatePairStatus.open;
  DuplicatesListing? _listing;

  final _chosen = ChosenPair();

  bool _isReading = false;

  /// Whether the last read of the list began with the first page.
  bool _isReadingAgain = false;

  /// Why the last read of the list failed.
  Object? _listError;

  /// Whether the answer to a decision was lost, and the list not read since.
  bool _isUnsure = false;

  bool _areDeletionsKnown = false;

  final _revisions = LibraryRevisions();

  /// The tracks that syncs deleted while the page was open.
  final _deletedTracks = <String>{};

  @override
  DuplicatesState build() {
    keepWhileOpen(ref, const OpenDuplicates());
    listenForArrivals(ref, const OpenDuplicates(), () {
      _readAgain();
      _show();
    });
    ref.listen(trackSyncProvider, _onSync);
    final before = _lastReading;
    final now = ref.watch(duplicatesReadingProvider);
    _lastReading = now;
    if (before == null) {
      _readAgain();
    } else {
      _takeDecisions(before.decisions, now.decisions);
      if (before.isOffline && !now.isOffline) _onReconnect();
    }
    _readIfDue();
    return _stateNow();
  }

  /// Everything but the library, which only a sync brings. What is on screen
  /// stays until the answers are there.
  void _readAgain({bool fromFirstPage = true}) {
    if (_reading.isOffline) return;
    _isUnsure = false;
    unawaited(_readSummary());
    unawaited(_readUnfinished());
    unawaited(_readList(again: fromFirstPage));
  }

  void _onReconnect() {
    final owesPage = _listError != null && !_isReadingAgain;
    _readAgain(fromFirstPage: _isUnsure || !owesPage);
  }

  void _onVerified() {
    // [_reading] stands still while another page covers this one, and the
    // server stays verified offline: asking then would never end.
    if (!ref.mounted || ref.read(offlineModeProvider)) return;
    if (_isUnsure) {
      _readAgain();
    } else {
      if (_summary.error is BindingNotVerified) unawaited(_readSummary());
      if (_listError is BindingNotVerified) {
        unawaited(_readList(again: _isReadingAgain));
      }
      if (!_areDeletionsKnown) unawaited(_readUnfinished());
    }
    _show();
  }

  void _takeDecisions(
    Map<String, PairDecision> before,
    Map<String, PairDecision> now,
  ) {
    var hasMoved = false;
    for (final MapEntry(:key, value: decision) in now.entries) {
      final last = before[key];
      if (identical(decision, last)) continue;
      hasMoved |= decision.confirmed != (last?.confirmed ?? decision.first);
      if (decision.isUnsure && !decision.isBeingSent) {
        _isUnsure = true;
        _reload.arm();
      }
    }
    if (hasMoved || _owesSummary && !_isSending) unawaited(_readSummary());
  }

  bool get _isSending =>
      _reading.decisions.values.any((decision) => decision.isBeingSent);

  void _onSync(
    AsyncValue<TrackSyncState>? before,
    AsyncValue<TrackSyncState> now,
  ) {
    final wasSyncing = before?.value?.isSyncing ?? false;
    final sync = now.value;
    if (!wasSyncing || sync == null || sync.isSyncing) return;
    final deleted = sync.deletedTrackUuids;
    _deletedTracks.addAll(deleted);
    // After a press of Refresh all is read again anyway.
    final hasSyncedLibrary =
        before?.value?.library is SyncingLine &&
        sync.library is NoSyncLine &&
        !_refresh.isOut;
    if (deleted.isNotEmpty || hasSyncedLibrary) unawaited(_readSummary());
    _show();
  }

  void _onRefreshed(SyncLine? end) {
    if (end is! NoSyncLine) return;
    _readAgain();
    _show();
  }

  Future<void> _readUnfinished() async {
    final isRead = await ref.read(deleteJobsManagerProvider).loadUnfinished();
    if (!isRead || !ref.mounted) return;
    _areDeletionsKnown = true;
    _show();
  }

  Future<void> _readSummary() async {
    if (_reading.isOffline) return;
    final number = ++_summaryReads;
    _owesSummary = false;
    final (summary: last, decisions: lastDecisions, error: _) = _summary;
    _summary = (summary: last, decisions: lastDecisions, error: null);
    try {
      final summary = await ref
          .read(duplicatePairsApiProvider)
          .duplicateSummary(waitForBinding: false);
      if (!ref.mounted || number != _summaryReads) return;
      _owesSummary = _isSending;
      if (_owesSummary && last != null) return;
      _summary = (summary: summary, decisions: _reading.decisions, error: null);
      if (_missesPairs) unawaited(_readList(again: true));
    } catch (error) {
      if (!ref.mounted || number != _summaryReads) return;
      _summary = (summary: last, decisions: lastDecisions, error: error);
      if (error is BindingNotVerified) _reload.arm();
    }
    _show();
  }

  /// Whether the list was read to its end and the summary counts other pairs
  /// than it has: the server found some since, or they were decided elsewhere.
  bool get _missesPairs {
    final listing = _listing;
    if (listing == null || listing.hasMore || _isReading) return false;
    final count = _stateNow().count;
    return !_reading.isOffline &&
        count != null &&
        count != _shownOf(listing).length;
  }

  /// Reads the next page, or [again] the pages from the first one, and goes on
  /// until there is a pair to show.
  Future<void> _readList({required bool again}) async {
    final number = ++_listReads;
    _isReading = true;
    _isReadingAgain = again;
    _listError = null;
    try {
      var next =
          (again ? null : _listing) ??
          DuplicatesListing(_filter, _reading.decisions);
      do {
        final page = await ref
            .read(duplicatePairsApiProvider)
            .listDuplicates(
              status: _filter.name,
              after: next.nextAfter,
              // Many pages may lie before the pair on screen.
              limit: again && _chosen.pair != null ? 100 : null,
              waitForBinding: false,
            );
        if (!ref.mounted || number != _listReads) return;
        next = next.withPage(page);
        if (again) _keepShownPair();
      } while (next.hasMore && !_hasPairToShow(next));
      _takeListing(next);
    } catch (error) {
      if (!ref.mounted || number != _listReads) return;
      _isReading = false;
      _listError = error;
      if (error is BindingNotVerified) _reload.arm();
    }
    _show();
  }

  /// So that a list read again is searched for the pair on screen.
  void _keepShownPair() => _chosen.pair = shownPair ?? _chosen.pair;

  void _takeListing(DuplicatesListing next) {
    _listing = next;
    _isReading = false;
    _chosen.takeListing(_shownOf(next));
  }

  List<DuplicatePairDto> _shownOf(DuplicatesListing? listing) =>
      listing?.shownWith(_reading.decisions, _deletedTracks) ?? const [];

  bool _hasPairToShow(DuplicatesListing listing) =>
      _chosen.isThereToShow(_shownOf(listing));

  /// What the library on this device has of the copies on screen.
  void hearOfCopies(Map<String, TrackUI?> copies) {
    _revisions.hear(copies);
    _show();
  }

  /// The pair on screen as the server listed it last.
  DuplicatePairDto? get shownPair {
    final shown = _shownOf(_listing);
    final place = _placeIn(shown);
    return place == null ? null : shown[place];
  }

  /// The place of the pair on screen in [shown], the pairs of [_listing].
  int? _placeIn(List<DuplicatePairDto> shown) => _chosen.placeOnScreen(
    shown,
    isMoreAwaited: _isReading && (_listing?.hasMore ?? false),
  );

  /// Reads the list again when the library has a newer copy of the pair on
  /// screen, or on when the pair to show is on a page that was not read yet.
  void _readIfDue() {
    final listing = _listing;
    if (listing == null || _isReading || _reading.isOffline) return;
    final pair = shownPair;
    if (pair != null && _revisions.askFor(pair)) {
      unawaited(_readList(again: true));
    } else if (listing.hasMore &&
        _listError == null &&
        !_hasPairToShow(listing)) {
      unawaited(_readList(again: false));
    }
  }

  DuplicatesState _stateNow() {
    final shown = _shownOf(_listing);
    return buildDuplicatesState(_reading, _summary, (
      filter: _filter,
      listing: _listing,
      shown: shown,
      place: _placeIn(shown),
      isReading: _isReading,
      isReadingAgain: _isReadingAgain,
      error: _listError,
    ), areDeletionsKnown: _areDeletionsKnown);
  }

  void _show() {
    _readIfDue();
    state = _stateNow();
  }

  @override
  void setFilter(DuplicatePairStatus filter) {
    if (filter == _filter) return;
    _filter = filter;
    _listing = null;
    _chosen.choose(null);
    _listError = null;
    if (_reading.isOffline) {
      _listReads++;
      _isReading = false;
    } else {
      unawaited(_readList(again: true));
    }
    _show();
  }

  @override
  void pressPrevious() {
    if (!state.canGoPrevious) return;
    final shown = _shownOf(_listing);
    _chosen.choose(shown[_placeIn(shown)! - 1]);
    _show();
  }

  @override
  void pressNext() {
    if (!state.canGoNext) return;
    final shown = _shownOf(_listing);
    final place = _placeIn(shown)!;
    if (place + 1 < shown.length) {
      _chosen.choose(shown[place + 1]);
    } else {
      _chosen.awaitNextAfter(shown[place]);
      unawaited(_readList(again: false));
    }
    _show();
  }

  @override
  void pressSetAside(String id) => _decide(
    id,
    on: DuplicatePairStatus.open,
    ref.read(duplicatesDecisionCommandsProvider).setAside,
  );

  @override
  void pressRestore(String id) => _decide(
    id,
    on: DuplicatePairStatus.dismissed,
    ref.read(duplicatesDecisionCommandsProvider).restore,
  );

  void _decide(
    String id,
    void Function(DuplicatePairDto pair) decide, {
    required DuplicatePairStatus on,
  }) {
    if (_filter != on || !state.canDecide || state.pair?.id != id) return;
    final pair = shownPair!;
    _chosen.choose(pair);
    decide(pair);
  }

  @override
  void pressRefresh() {
    if (state.canRefresh) unawaited(_refresh.press());
  }

  @override
  void retry() {
    if (_reading.isOffline) return;
    if (_summary.error != null) unawaited(_readSummary());
    if (_listError != null) unawaited(_readList(again: _isReadingAgain));
    if (!_areDeletionsKnown) unawaited(_readUnfinished());
    _show();
  }
}

final duplicatesStateProvider =
    NotifierProvider.autoDispose<DuplicatesViewModel, DuplicatesState>(
      DuplicatesViewModel.new,
    );

final duplicatesCommandsProvider = Provider.autoDispose<DuplicatesCommands>(
  (ref) => ref.watch(duplicatesStateProvider.notifier),
);
