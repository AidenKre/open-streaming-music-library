import 'dart:async';

import 'package:drift/drift.dart';
import 'package:frontend/database/database.dart';

/// The pause that has a burst of writes, as a sync makes them, reach the screen
/// in a few steps.
const burstQuietTime = Duration(milliseconds: 150);

/// A stream of [read]'s result: [read] runs in one transaction on listen and
/// again whenever a table in [tables] changes.
///
/// The table updates are subscribed before the first read, so a change during
/// it reads again. At most one read is in flight: changes that arrive
/// meanwhile, or while the subscription is paused, only mark the stream dirty
/// and fold into one follow-up read, so the latest state always wins and a
/// burst of writes costs a bounded number of reads. After each read none
/// starts for [quietTime]; a change that arrived by then is read at its end.
/// A failed read, or an error of the update stream, reaches the stream as an
/// error; a change that arrived during a failed read is read like any other.
/// Nothing is shared between calls; after cancel no read starts and nothing is
/// emitted.
Stream<T> watchTables<T>(
  AppDatabase db,
  Iterable<ResultSetImplementation<Object?, Object?>> tables,
  Future<T> Function() read, {
  Duration quietTime = Duration.zero,
}) => _TableWatch(db, tables, read, quietTime)._controller.stream;

class _TableWatch<T> {
  _TableWatch(this._db, this._tables, this._read, this._quietTime);

  final AppDatabase _db;
  final Iterable<ResultSetImplementation<Object?, Object?>> _tables;
  final Future<T> Function() _read;
  final Duration _quietTime;

  late final _controller = StreamController<T>(
    onListen: _listen,
    onResume: _readIfDue,
    onCancel: _cancel,
  );
  StreamSubscription<Set<TableUpdate>>? _updates;
  Timer? _quiet;
  bool _cancelled = false;
  bool _dirty = false;
  bool _reading = false;

  void _listen() {
    _updates = _db
        .tableUpdates(TableUpdateQuery.onAllTables(_tables))
        .listen((_) => _markDirty(), onError: _addError);
    _markDirty();
  }

  void _markDirty() {
    _dirty = true;
    _readIfDue();
  }

  void _readIfDue() {
    final isFree = !_reading && _quiet == null && !_controller.isPaused;
    if (_dirty && isFree && !_cancelled) unawaited(_readOnce());
  }

  Future<void> _readOnce() async {
    _reading = true;
    _dirty = false;
    try {
      final result = await _db.transaction(_read);
      if (!_cancelled) _controller.add(result);
    } catch (e, st) {
      _addError(e, st);
    } finally {
      _reading = false;
    }
    if (_quietTime > Duration.zero && !_cancelled) {
      _quiet = Timer(_quietTime, () {
        _quiet = null;
        _readIfDue();
      });
    }
    _readIfDue();
  }

  void _addError(Object error, StackTrace stack) {
    if (!_cancelled) _controller.addError(error, stack);
  }

  Future<void> _cancel() async {
    _cancelled = true;
    _quiet?.cancel();
    await _updates?.cancel();
    _updates = null;
    unawaited(_controller.close());
  }
}
