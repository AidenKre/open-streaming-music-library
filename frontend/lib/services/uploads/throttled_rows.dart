import 'dart:async';

import 'package:drift/drift.dart'
    show ResultSetImplementation, Selectable, TableUpdateQuery;
import 'package:frontend/database/database.dart';

/// [select]'s rows, read once at subscription and again after a write to
/// any of [tables]: at once when the last read started at least [gap] ago,
/// else once, at the end of that gap, however many writes came between. One
/// read is in flight at a time: a write during a read makes one more read
/// follow it. Cancelling the subscription cancels the timer and the wait for
/// writes.
Stream<List<T>> throttledRows<T>(
  AppDatabase db,
  Selectable<T> select, {
  required Set<ResultSetImplementation<dynamic, dynamic>> tables,
  required Duration gap,
}) => Stream.multi((controller) {
  var closed = false;
  var running = false;
  var dirty = false;
  Timer? wait;

  void start() {
    running = true;
    dirty = false;
    wait = Timer(gap, () {
      wait = null;
      if (dirty && !running) start();
    });
    unawaited(
      select.get().then(
        (rows) {
          if (closed) return;
          running = false;
          controller.add(rows);
          if (dirty && wait == null) start();
        },
        onError: (Object error, StackTrace stack) {
          if (closed) return;
          running = false;
          controller.addError(error, stack);
          if (dirty && wait == null) start();
        },
      ),
    );
  }

  final updates = db.tableUpdates(TableUpdateQuery.onAllTables(tables)).listen((
    _,
  ) {
    if (running || wait != null) {
      dirty = true;
    } else {
      start();
    }
  });
  start();

  controller.onCancel = () {
    closed = true;
    wait?.cancel();
    wait = null;
    return updates.cancel();
  };
});
