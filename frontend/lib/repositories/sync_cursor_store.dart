import 'package:drift/drift.dart' show Value;
import 'package:frontend/database/database.dart';

/// The server was restored from an older backup: it does not know the start
/// mark this client sent, or its `latestRevision` is below the requested
/// `after`. Nothing from that response was applied.
class ServerRegressedException implements Exception {
  ServerRegressedException({
    required this.requestedAfter,
    required this.latestRevision,
  });
  final int requestedAfter;
  final int latestRevision;

  @override
  String toString() =>
      'ServerRegressedException(requested after $requestedAfter, '
      'server latest $latestRevision)';
}

/// A server change stream with its own watermark; [name] is the stored
/// `sync_cursors.stream` key.
enum SyncStream { catalog, history }

/// The place up to which a stream has been read, and the start mark that the
/// server sent with it: the random name of the run that gave out [value]. A
/// server that does not know the mark was restored from an older copy.
typedef SyncPlace = ({int value, String? startMark});

/// Durable per-stream sync cursors, kept in Drift so a page's
/// application and its cursor advance commit in one transaction.
class SyncCursorStore {
  SyncCursorStore(this._db);

  final AppDatabase _db;

  /// The stream's place; 0 without a mark when none has been stored.
  Future<SyncPlace> place(SyncStream stream) async {
    final row = await (_db.select(
      _db.syncCursors,
    )..where((c) => c.stream.equals(stream.name))).getSingleOrNull();
    return (value: row?.value ?? 0, startMark: row?.startMark);
  }

  /// The stream's cursor; 0 when none has been stored.
  Future<int> read(SyncStream stream) async => (await place(stream)).value;

  /// Must run inside the caller's Drift transaction (page apply + cursor).
  /// [startMark] replaces the stored mark, also when it is null.
  Future<void> write(SyncStream stream, int value, {String? startMark}) async {
    await _db
        .into(_db.syncCursors)
        .insertOnConflictUpdate(
          SyncCursorsCompanion.insert(
            stream: stream.name,
            value: value,
            startMark: Value(startMark),
          ),
        );
  }
}
