import 'dart:async';
import 'dart:math' show max;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:frontend/features/queue/viewmodel/queue_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/repositories/queue_facts_repository.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:riverpod/riverpod.dart';

/// Where the list stands: [entryId] is its first row on screen, scrolled
/// [offset] past its top, and [rowsBelow] more rows show.
typedef _Top = ({int entryId, double offset, int rowsBelow});

/// Where the current track stands on screen: under [rowsAbove] rows, of which
/// the first is scrolled [offset] past its top, and over [rowsBelow].
typedef _OnScreen = ({int rowsAbove, double offset, int rowsBelow});

/// The rows of the queue that one place shows, and the row it stands at. After
/// each change of the queue it reads its stretch again around that row, or
/// around the current track while that is in view.
///
/// Not a `PagedWindow`: that begins at the first row of its list and grows at
/// one end only.
class QueueRowsWindow {
  QueueRowsWindow(
    this._facts, {
    required bool startsAfterCurrent,
    required VoidCallback onChange,
  }) : _startsAfterCurrent = startsAfterCurrent,
       _onChange = onChange;

  static const _rowsBefore = 40;
  static const _rowsAfter = 60;
  static const _page = 80;

  final QueueFactsRepository _facts;

  /// Whether the first row is the first track to come.
  final bool _startsAfterCurrent;
  final VoidCallback _onChange;

  int? _sessionId;
  int? _currentId;
  StreamSubscription<QueueStretch?>? _changes;
  QueueStretch? _stretch;
  bool _addsBefore = false;
  bool _addsAfter = false;
  bool _failed = false;

  /// Null before the first rows. Where [_startsAfterCurrent], null until the
  /// view has reported one: until then its list is left where it is.
  _Top? _top;

  /// Set until the rows around the current track are read that the list then
  /// moves to.
  _OnScreen? _movesTo;

  /// The stored queue whose rows these are; null while nothing plays.
  int? get sessionId => _sessionId;

  List<QueueTrackEntry> get entries => _stretch?.entries ?? const [];

  bool get _hasBefore => !_startsAfterCurrent && (_stretch?.start ?? 0) > 0;

  bool get _hasAfter => switch (_stretch) {
    (:final end, :final total, entries: _, places: _, start: _) => end < total,
    null => false,
  };

  LoadStatus get status {
    if (_sessionId == null) return const EmptyStatus();
    if (_failed && !_addsBefore && !_addsAfter) {
      return const ErrorStatus(message: queueLoadFailedMessage, canRetry: true);
    }
    if (_stretch == null) return const LoadingStatus();
    return entries.isEmpty ? const EmptyStatus() : const ReadyStatus();
  }

  LoadStatus get beforeStatus => _pageStatus(_hasBefore, isAsked: _addsBefore);

  LoadStatus get afterStatus => _pageStatus(_hasAfter, isAsked: _addsAfter);

  LoadStatus _pageStatus(bool hasMore, {required bool isAsked}) {
    if (!hasMore) return const ReadyStatus();
    return _failed && isAsked
        ? const ErrorStatus(message: queueRowsFailedMessage, canRetry: true)
        : const LoadingStatus();
  }

  QueuePlace? get place {
    final top = _top;
    final index = _indexOf(top?.entryId);
    return top == null || index == null ? null : QueuePlace(index, top.offset);
  }

  /// The place of the current track in the play order, as of the last read.
  /// Null when that does not tell it.
  int? get currentPlayPosition {
    // Rows that begin after the current track never have it, also while the
    // rows from before a step still have the track that plays by now.
    if (_startsAfterCurrent) {
      final start = _stretch?.start;
      return start == null ? null : start - 1;
    }
    final index = _indexOf(_currentId);
    return index == null ? null : entries[index].playPosition;
  }

  bool get showsCurrent => _currentOnScreen != null;

  /// Null while the current track is not in view.
  _OnScreen? get _currentOnScreen {
    final top = _top;
    final first = _indexOf(top?.entryId);
    final current = _indexOf(_currentId);
    if (top == null || first == null || current == null) return null;
    final (entryId: _, :offset, :rowsBelow) = top;
    final rowsAbove = current - first;
    if (rowsAbove < 0 || rowsAbove > rowsBelow) return null;
    return (
      rowsAbove: rowsAbove,
      offset: offset,
      rowsBelow: rowsBelow - rowsAbove,
    );
  }

  /// Whether the list stands above the first row that is there, where the
  /// title is, or what the page has there.
  bool get _isAboveRows {
    final top = _top;
    return top != null && top.offset < 0 && _indexOf(top.entryId) == 0;
  }

  int? _indexOf(int? entryId) {
    if (entryId == null) return null;
    final index = entries.indexWhere((entry) => entry.itemId == entryId);
    return index < 0 ? null : index;
  }

  /// The player stands on the entry [currentId] of the queue [sessionId].
  void follow({required int? sessionId, required int? currentId}) {
    if (sessionId == null || currentId == null) {
      close();
      _forget();
      _onChange();
      return;
    }
    final isOther = sessionId != _sessionId;
    if (!isOther && currentId == _currentId) return;
    if (isOther) _forget();
    final onScreen = _currentOnScreen;
    _sessionId = sessionId;
    _currentId = currentId;
    if (_startsAfterCurrent) {
      _read();
    } else if (_stretch == null || _movesTo != null) {
      _movesTo ??= (rowsAbove: 0, offset: 0, rowsBelow: 0);
      _read();
    } else if (onScreen != null) {
      _movesTo = onScreen;
      if (_indexOf(currentId) == null) {
        _read();
      } else {
        _moveToCurrent();
      }
    }
    _onChange();
  }

  void _forget() {
    _sessionId = null;
    _currentId = null;
    _stretch = null;
    _top = null;
    _movesTo = null;
    _addsBefore = _addsAfter = _failed = false;
  }

  /// See `QueueCommands.reportTop`.
  void reportTop(int entryId, double offset, {required int lastEntryId}) {
    final first = _indexOf(entryId);
    if (first == null) return;
    final last = _indexOf(lastEntryId) ?? first;
    _top = (entryId: entryId, offset: offset, rowsBelow: max(0, last - first));
  }

  void loadBefore() {
    if (_addsBefore || !_hasBefore) return;
    _addsBefore = true;
    _read();
    _onChange();
  }

  void loadAfter() {
    if (_addsAfter || !_hasAfter) return;
    _addsAfter = true;
    _read();
    _onChange();
  }

  void retry() {
    if (!_failed) return;
    _read();
    _onChange();
  }

  /// No change is read until [resume]; then the last one is.
  void pause() => _changes?.pause();

  void resume() => _changes?.resume();

  void close() {
    unawaited(_changes?.cancel());
    _changes = null;
  }

  /// Reads the rows, and again after each change of the queue or the library.
  /// An answer of the read before it is not waited for any more.
  void _read() {
    close();
    _failed = false;
    _changes = _facts
        .watchStretch(_sessionId!, _span)
        .listen(_onAnswer, onError: _onError);
  }

  /// The stretch to read now. What of the queue is shown to its end is read to
  /// a new end too, as long as that is near.
  StretchSpan _span() {
    final stretch = _stretch;
    if (_startsAfterCurrent) {
      final rows = stretch == null ? 0 : stretch.end - stretch.start;
      return (
        anchors: [_currentId!],
        before: -1,
        after: _hasAfter
            ? rows + (_addsAfter ? _page : 0)
            : max(rows, _rowsAfter),
      );
    }
    final top = _indexOf(_top?.entryId);
    if (stretch == null || _movesTo != null || top == null) {
      return (anchors: [_currentId!], before: _rowsBefore, after: _rowsAfter);
    }
    final onScreen = _currentOnScreen;
    final around = onScreen == null ? top : top + onScreen.rowsAbove;
    final at = entries[around].playPosition;
    final before = at - stretch.start;
    final after = stretch.end - 1 - at;
    // Above the rows the list goes on to the first of the queue, which is then
    // read at once and not page by page.
    final addedBefore = _isAboveRows ? stretch.start : _page;
    return (
      anchors: [entries[around].itemId, ..._fromTop(top), _currentId!],
      before: _hasBefore
          ? before + (_addsBefore ? addedBefore : 0)
          : max(before, _rowsBefore),
      after: _hasAfter
          ? after + (_addsAfter ? _page : 0)
          : max(after, _rowsAfter),
    );
  }

  /// The entries in the order in which the list goes to them: that at [top],
  /// those after it, then those before it from the nearest.
  Iterable<int> _fromTop(int top) => [
    ...entries.skip(top),
    ...entries.take(top).toList().reversed,
  ].map((entry) => entry.itemId);

  void _onAnswer(QueueStretch? stretch) {
    _failed = false;
    if (stretch == null) {
      // The current entry has left the queue, and the player goes on to
      // another one in a moment.
      if (!_startsAfterCurrent) {
        _movesTo ??= (rowsAbove: 0, offset: 0, rowsBelow: 0);
      }
      return;
    }
    final top = _indexOf(_top?.entryId);
    final goesTo = top == null ? const <int>[] : _fromTop(top);
    final onScreen = _currentOnScreen;
    final isAboveRows = _isAboveRows;
    final hasNewOrder = _hasNewOrder(stretch);
    _stretch = stretch;
    _addsBefore = _addsAfter = false;
    if (hasNewOrder && _indexOf(_currentId) != null) _movesTo ??= onScreen;
    if (_movesTo != null) {
      _moveToCurrent();
    } else if (_top case (entryId: _, :final offset, :final rowsBelow)?) {
      final kept = {for (final entry in entries) entry.itemId};
      // There the list stays, also when rows come in before the first.
      final entryId = isAboveRows
          ? entries.firstOrNull?.itemId
          : goesTo.where(kept.contains).firstOrNull;
      _top = entryId == null
          ? null
          : (entryId: entryId, offset: offset, rowsBelow: rowsBelow);
    }
    _onChange();
  }

  /// Whether entries shown until now follow each other in another order.
  bool _hasNewOrder(QueueStretch next) => !entries
      .map((entry) => next.places[entry.itemId])
      .nonNulls
      .isSorted((a, b) => a.compareTo(b));

  /// Has the current track stand where [_movesTo] says, or nearer the top when
  /// too few rows are above it.
  void _moveToCurrent() {
    final current = _indexOf(_currentId);
    final to = _movesTo;
    if (current == null || to == null) return;
    _movesTo = null;
    final (:rowsAbove, :offset, :rowsBelow) = to;
    final top = current - rowsAbove;
    _top = (
      entryId: entries[max(0, top)].itemId,
      offset: top < 0 ? 0 : offset,
      rowsBelow: rowsAbove + rowsBelow,
    );
  }

  void _onError(Object error, StackTrace stack) {
    // Only the type: an error's text can carry paths or SQL.
    debugPrint('reading the queue failed: ${error.runtimeType}');
    _failed = true;
    _onChange();
  }
}

/// Where the player stands. Each place has a provider of its own, as nothing
/// else holds a change back while nobody listens (see `keepWhileOpen`).
final _shownEntryProvider = Provider.autoDispose
    .family<({int? sessionId, int? currentId}), QueuePlacement>(
      (ref, _) => ref.watch(
        queuePlayerProvider.select(
          (s) =>
              (sessionId: s.queue.sessionId, currentId: s.queue.currentItemId),
        ),
      ),
    );

/// The rows of each place. It rests while nobody listens.
final queueRowsWindowProvider = Provider.autoDispose
    .family<QueueRowsWindow, QueuePlacement>((ref, placement) {
      final window = QueueRowsWindow(
        ref.watch(queueFactsRepositoryProvider),
        startsAfterCurrent: placement.startsAfterCurrent,
        onChange: ref.notifyListeners,
      );
      ref
        ..onCancel(window.pause)
        ..onResume(window.resume)
        ..onDispose(window.close)
        ..listen(
          _shownEntryProvider(placement),
          (_, shown) => window.follow(
            sessionId: shown.sessionId,
            currentId: shown.currentId,
          ),
          fireImmediately: true,
        );
      return window;
    });
