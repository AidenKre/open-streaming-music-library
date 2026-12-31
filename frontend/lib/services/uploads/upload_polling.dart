// The poll of the upload manager: the timer that asks for a pass while
// Uploads is visible, the follow window in which a hidden page still follows
// this device's own commits, and the latest summary of each batch. Model
// code: no UI, no navigation.
import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, mapEquals;
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/services/clock.dart';

/// A batch list that repeated a cursor: a broken read, not a complete one.
/// [received] holds the latest summary of each batch on the pages that did
/// arrive.
class BatchListRepeatedCursor extends StateError {
  BatchListRepeatedCursor(Map<String, UploadBatch> received)
    : received = Map.unmodifiable(received),
      super('batch list repeated a cursor');
  final Map<String, UploadBatch> received;
}

class UploadPolling {
  UploadPolling({
    required this.api,
    required Clock clock,
    required Timer Function(Duration, void Function()) timer,
    required bool Function() isClosed,
    required bool Function() isVisible,
    required bool Function() isOffline,
    required void Function() onTick,
    required void Function() requestPass,
    required Future<bool> Function() anyRunActive,
  }) : _clock = clock,
       _timer = timer,
       _isClosed = isClosed,
       _isVisible = isVisible,
       _isOffline = isOffline,
       _onTick = onTick,
       _requestPass = requestPass,
       _anyRunActive = anyRunActive;

  /// How often a visible Uploads page, or a hidden one following its own
  /// commits, asks for the items' server states.
  static const visibleInterval = Duration(seconds: 5);

  /// How often a hidden Uploads page polls while a run is active.
  static const hiddenInterval = Duration(seconds: 15);

  /// How many batch summaries the batch list is read with, a page at a time.
  static const batchPageSize = 100;

  /// While Uploads is hidden, the poll follows this device's own commits for
  /// at most this long after the last one was sent (or the manager started):
  /// at most followLimit / visibleInterval reads of each own batch's item
  /// pages per window (a wall-clock window, so it also ends across a
  /// suspend). It stops at a terminal state, the window's end (also while
  /// offline), a 401, an instance change and quiesce; while offline it asks
  /// for nothing and resumes inside the window when the connection returns.
  static const followLimit = Duration(minutes: 10);

  final UploadsApi api;
  final Clock _clock;
  final Timer Function(Duration, void Function()) _timer;
  final bool Function() _isClosed;
  final bool Function() _isVisible;
  final bool Function() _isOffline;
  final void Function() _onTick;
  final void Function() _requestPass;
  final Future<bool> Function() _anyRunActive;

  final _batches = ValueNotifier<Map<String, UploadBatch>>(const {});

  /// The latest summary of each batch, by batch UUID.
  ValueListenable<Map<String, UploadBatch>> get batches => _batches;

  /// The summary of each batch (its counts and update time) as it was when
  /// its item pages were last read to the end; a batch is read again only
  /// when either differs.
  final _readSummaries = <String, ({Map<String, int> counts, int updatedAt})>{};

  /// The batches in which this device changed an item on the server since
  /// their item pages were last read: its own picture is then ahead of that
  /// read, so they are read whatever their summaries say.
  final _changedHere = <String>{};

  /// The batches whose item pages are being read, each with whether this
  /// device changed an item of it since the read began.
  final _reading = <String, bool>{};

  /// Whether the batch list is owed one read whatever else holds: set at
  /// page entry, after this device changed an item on the server, after a
  /// run ended and after another server answered; a read clears it, a read
  /// that throws keeps it.
  bool _listOwed = false;

  /// Whether a visible page reads the batch list at its next poll even with
  /// no run active.
  bool get listOwed => _listOwed;

  /// The batch list is read at the next visible poll.
  void listAgain() => _listOwed = true;

  Timer? _pollTimer;

  /// Counts every [arm] and [cancel]: a tick that resumes after its read
  /// under another count was stopped or replaced meanwhile and does nothing.
  int _generation = 0;

  /// When (UTC ms) the batch list was last read; null before the first read.
  int? _listReadAt;

  /// Whether a hidden page may read the batch list now: not within
  /// [hiddenInterval] of the last read, whatever the follow window says. A
  /// clock set back to before the last read counts as due.
  bool get hiddenListDue =>
      _listReadAt == null ||
      _clock.nowUtcMs() < _listReadAt! ||
      _clock.nowUtcMs() - _listReadAt! >= hiddenInterval.inMilliseconds;

  /// Until when (UTC ms) a hidden Uploads page still follows this device's
  /// own commits; null when nothing is followed.
  int? _followUntil;

  /// Whether a follow window was begun and not ended.
  bool get hasFollowWindow => _followUntil != null;

  /// Whether the follow window is open now.
  bool get following =>
      _followUntil != null && _clock.nowUtcMs() < _followUntil!;

  bool _armedSlow = false;

  /// Whether the armed timer is the hidden page's slow one.
  bool get armedSlow => armed && _armedSlow;

  /// Whether the poll timer is waiting to fire.
  bool get armed => _pollTimer?.isActive == true;

  /// Opens the follow window for [followLimit] from now.
  void followFromNow() {
    _followUntil = _clock.nowUtcMs() + followLimit.inMilliseconds;
  }

  /// Ends the follow window.
  void stopFollowing() => _followUntil = null;

  /// Stops the poll timer.
  void cancel() {
    _generation++;
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  /// The hidden poll's question: whether a run is
  /// active while Uploads is hidden, `preparing` or with a file that can
  /// still move without the person.
  Future<bool> runActive() => _anyRunActive();

  /// Reads every page of the batch list ([batchPageSize] summaries a page)
  /// and keeps the latest summary of each batch. A read that throws leaves
  /// the summaries as they were.
  Future<void> refreshBatches({Future<void>? abortTrigger}) async {
    _listReadAt = _clock.nowUtcMs();
    final owed = _listOwed;
    _listOwed = false;
    final fresh = <String, UploadBatch>{};
    String? cursor;
    // A repeated cursor would loop forever, and a list that repeats one is
    // a broken read, not a complete one.
    final seenCursors = <String>{};
    try {
      do {
        final page = await api.listBatches(
          after: cursor,
          limit: batchPageSize,
          abortTrigger: abortTrigger,
        );
        for (final b in page.batches) {
          fresh[b.batchUuid] = b;
        }
        cursor = page.nextAfter;
        if (cursor != null && !seenCursors.add(cursor)) {
          throw BatchListRepeatedCursor(fresh);
        }
      } while (cursor != null);
    } catch (_) {
      _listOwed = _listOwed || owed;
      rethrow;
    }
    _readSummaries.removeWhere((uuid, _) => !fresh.containsKey(uuid));
    final old = _batches.value;
    if (old.length == fresh.length &&
        fresh.entries.every((e) => _same(old[e.key], e.value))) {
      return;
    }
    _batches.value = Map.unmodifiable(fresh);
  }

  static bool _same(UploadBatch? a, UploadBatch b) =>
      a != null &&
      a.label == b.label &&
      a.updatedAt == b.updatedAt &&
      a.itemCount == b.itemCount &&
      mapEquals(a.stateCounts, b.stateCounts);

  /// Whether the item pages of [batchUuid] are to be read: this device
  /// changed one of its items on the server since the last complete read, or
  /// its counts or update time differ from those at that read. A batch the
  /// list does not name (the server may have forgotten it, which only a read
  /// tells) is read when [readUnlisted] is true.
  bool needsItems(String batchUuid, {required bool readUnlisted}) {
    final summary = _batches.value[batchUuid];
    if (summary == null) return readUnlisted;
    if (_changedHere.contains(batchUuid)) return true;
    final read = _readSummaries[batchUuid];
    return read == null ||
        read.updatedAt != summary.updatedAt ||
        !mapEquals(read.counts, summary.stateCounts);
  }

  /// This device changed an item of [batchUuid] on the server (a commit, a
  /// cancel, a retry, a review decision the server accepted): its item pages
  /// are read at the next poll, and so is the batch list.
  void changedHere(String batchUuid) {
    _changedHere.add(batchUuid);
    if (_reading.containsKey(batchUuid)) _reading[batchUuid] = true;
    _listOwed = true;
  }

  /// A read of the item pages of [batchUuid] begins.
  void reading(String batchUuid) => _reading[batchUuid] = false;

  /// The item pages of [batchUuid] were read to the end. A read during which
  /// this device changed an item does not count: the batch is read again.
  void itemsRead(String batchUuid) {
    if (_reading.remove(batchUuid) ?? false) return;
    _changedHere.remove(batchUuid);
    final summary = _batches.value[batchUuid];
    if (summary != null) {
      _readSummaries[batchUuid] = (
        counts: summary.stateCounts,
        updatedAt: summary.updatedAt,
      );
    }
  }

  /// Forgets every summary (another server answered); the list is owed again.
  void clearBatches() {
    _readSummaries.clear();
    _changedHere.clear();
    _listOwed = true;
    if (_batches.value.isNotEmpty) _batches.value = const {};
  }

  /// Arms the poll timer: while the page is visible or a follow window is
  /// open each tick asks for a pass every [visibleInterval]; while it is
  /// hidden and a run is active, every [hiddenInterval].
  void arm({bool hiddenRun = false}) {
    if (_isClosed()) return; // a pass ending after quiesce
    final slow = hiddenRun && !_isVisible();
    _pollTimer?.cancel();
    _armedSlow = slow;
    final generation = ++_generation;
    _pollTimer = _timer(slow ? hiddenInterval : visibleInterval, () async {
      if (_isClosed()) return;
      // Time alone ends "being sent", also while no pass runs.
      _onTick();
      if (_isVisible() || (following && !_isOffline())) {
        if (!_isOffline()) _requestPass();
        arm();
        return;
      }
      final bool active;
      try {
        active = await _anyRunActive();
      } catch (e) {
        if (generation != _generation) return;
        // A failed read costs one slow interval, not the rest of the run.
        developer.log('${e.runtimeType}', name: 'UploadPolling');
        arm(hiddenRun: true);
        return;
      }
      if (generation != _generation || !active || _isClosed()) return;
      if (_isVisible()) {
        arm();
        return;
      }
      if (!_isOffline()) _requestPass();
      arm(hiddenRun: true);
    });
  }
}
