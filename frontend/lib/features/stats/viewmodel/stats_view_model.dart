import 'dart:async';
import 'dart:developer' as developer;
import 'dart:ui' show Rect;

import 'package:frontend/features/stats/viewmodel/build_stats_state.dart';
import 'package:frontend/features/stats/viewmodel/stats_commands.dart';
import 'package:frontend/features/stats/viewmodel/stats_picker_page.dart';
import 'package:frontend/features/stats/viewmodel/stats_reading.dart';
import 'package:frontend/features/stats/viewmodel/stats_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/first_weekday.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/listening_stats_service.dart';
import 'package:riverpod/riverpod.dart';

/// The statistics page. It lives as long as the page is open on some tab.
class StatsViewModel extends ViewModel<StatsState> implements StatsCommands {
  late final _runner = LibraryActionRunner(() => ref, onBusy: (_) => _show());
  late StatsReading _reading;
  bool _isOpened = false;
  StatsFrame _frame = StatsFrame.month;

  /// Null for all time.
  LocalPeriodRange? _period;

  /// Null while the picker is closed.
  StatsPickerPage? _pickerPage;

  /// The last one taken of [_range]; null until there is one.
  StatsSnapshot? _snapshot;
  bool _hasFailed = false;

  /// How many snapshots were asked for: only the last one may be shown.
  int _asked = 0;
  bool _isRefreshing = false;

  @override
  StatsState build() {
    keepWhileOpen(ref, const OpenStats());
    _listenForReturns();
    _reading = ref.watch(
      statsReadingProvider((
        snapshot: _snapshot,
        pickerRange: _pickerPage?.range,
      )),
    );
    if (!_isOpened) {
      _isOpened = true;
      _period = _periodOf(_frame, _reading.today);
      unawaited(_takeSnapshot());
    }
    return _currentState();
  }

  /// Takes the numbers again when the page comes to the front, and when it is
  /// opened on one more tab.
  void _listenForReturns() => ref.listen(
    navigationProvider.select(
      (now) => (
        fronts: now.frontCountOf(const OpenStats()),
        pages: [
          for (final stack in now.stacks.values)
            ...stack.whereType<OpenStats>(),
        ].length,
      ),
    ),
    (before, now) {
      final (:fronts, :pages) = before ?? now;
      final isOnOneMore = pages > 0 && now.pages > pages;
      if (now.fronts > fronts || isOnOneMore) unawaited(_takeSnapshot());
    },
  );

  StatsState _currentState() => buildStatsState(
    _reading,
    (frame: _frame, period: _period, pickerPage: _pickerPage),
    (offsetAt: ref.read(zoneOffsetProvider), firstWeekday: _firstWeekday),
    hasFailed: _hasFailed,
    isBusy: _runner.busy,
  );

  void _show() => state = _currentState();

  int get _firstWeekday =>
      firstWeekdayOfLocale(ref.read(capabilitiesProvider).localeName);

  StatsRange get _range => _period ?? const LocalAllTimeRange();

  LocalPeriodRange? _periodOf(StatsFrame frame, DateTime date) =>
      frame.periodOf(date, firstWeekday: _firstWeekday);

  Future<void> _takeSnapshot() async {
    final number = ++_asked;
    _hasFailed = false;
    StatsSnapshot? taken;
    try {
      taken = await ref.read(listeningStatsServiceProvider).snapshot(_range);
    } catch (error) {
      _log('The statistics could not be read', error);
    }
    if (!ref.mounted || number != _asked) return;
    _hasFailed = taken == null;
    _snapshot = taken ?? _snapshot;
    ref.invalidateSelf();
  }

  // Only the type: an error's text can carry paths or SQL.
  static void _log(String what, Object error) =>
      developer.log('$what: ${error.runtimeType}', name: 'StatsViewModel');

  void _goTo(StatsFrame frame, LocalPeriodRange? period) {
    _pickerPage = null;
    if (frame != _frame || period != _period) {
      _frame = frame;
      _period = period;
      _snapshot = null;
      unawaited(_takeSnapshot());
    }
    ref.invalidateSelf();
  }

  @override
  void setFrame(StatsFrame frame) {
    if (frame == state.frame) return;
    final today = _reading.today;
    final last = _period?.lastDate ?? today;
    _goTo(frame, _periodOf(frame, last.isBefore(today) ? last : today));
  }

  @override
  void pressPrevious() {
    if (_period case final period?) _goTo(_frame, period.previous);
  }

  @override
  void pressNext() {
    if (state.period?.canGoNext ?? false) _goTo(_frame, _period!.next);
  }

  @override
  void pressCurrentPeriod() {
    if (state.period?.canGoToCurrent ?? false) {
      _goTo(_frame, _periodOf(_frame, _reading.today));
    }
  }

  @override
  void pressPeriod() {
    if (_period case final period?) {
      _turnPicker(StatsPickerPage.of(_frame, period, today: _reading.today));
    }
  }

  void _turnPicker(StatsPickerPage? page) {
    _pickerPage = page;
    ref.invalidateSelf();
  }

  @override
  void closePicker() => _turnPicker(null);

  @override
  void pressPickerPrevious() {
    if (_pickerPage case final page?) _turnPicker(page.previous);
  }

  @override
  void pressPickerNext() {
    if (state.picker?.canGoNext ?? false) _turnPicker(_pickerPage!.next);
  }

  @override
  void pickPeriod(DateTime date) {
    final cells = state.picker?.cells ?? const [];
    if (cells.any((cell) => cell.date == date && !cell.isInFuture)) {
      _goTo(_frame, _periodOf(_frame, date));
    }
  }

  StatsItem? _find(ItemKind kind, String id) =>
      _reading.items[kind]?.where((shown) => shown.item.id == id).firstOrNull;

  @override
  void tapRow(ItemKind kind, String id) {
    final found = _find(kind, id);
    if (found == null || !found.canTap) return;
    switch (found.item) {
      case ArtistItem(:final scope):
        _open(OpenArtist(scope));
      case AlbumItem(:final scope):
        _open(OpenAlbum(scope));
      case TrackItem(:final track):
        unawaited(_runner.run((actions) => actions.playStatsTrack(track)));
    }
  }

  void _open(Destination page) => ref.read(effectsCommandsProvider).open(page);

  @override
  void longPressRow(ItemKind kind, String id, Rect anchor) =>
      _openMenu(kind, id, anchor);

  @override
  void rightClickRow(ItemKind kind, String id, Rect anchor) =>
      _openMenu(kind, id, anchor);

  void _openMenu(ItemKind kind, String id, Rect anchor) {
    final found = _find(kind, id);
    if (found == null || found.isGone) return;
    _open(OpenItemMenu(LibraryItemSubject(found.item.scope), anchor));
  }

  @override
  void pressSeeAll(ItemKind kind) {
    if (state.numbers != null) _open(OpenRanking(kind, _range));
  }

  @override
  void pressRefresh() {
    if (state.canRefresh && !_isRefreshing) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    _isRefreshing = true;
    // The listens of other devices come with the history, not the library.
    final history = ref.read(historyRunnerProvider)
      ..request('refresh', bypassBackoff: true);
    try {
      final end = await ref
          .read(trackSyncProvider.notifier)
          .syncFreshForUserAction();
      if (end is! NoSyncLine) return;
      await history.whenIdle();
      if (ref.mounted) unawaited(_takeSnapshot());
    } catch (error) {
      _log('The library sync ended', error);
    } finally {
      _isRefreshing = false;
    }
  }

  @override
  void retry() {
    if (state.status is! ErrorStatus) return;
    unawaited(_takeSnapshot());
    _show();
  }
}

final statsStateProvider =
    NotifierProvider.autoDispose<StatsViewModel, StatsState>(
      StatsViewModel.new,
    );

final statsCommandsProvider = Provider.autoDispose<StatsCommands>(
  (ref) => ref.watch(statsStateProvider.notifier),
);
