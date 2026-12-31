import 'package:drift/drift.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/binding_errors.dart';
import 'package:frontend/models/instance_stamp.dart';
import 'package:uuid/uuid.dart';

export 'package:frontend/models/binding_errors.dart';

/// The local binding to one server and one of its users: the
/// `server_binding` row.
class ServerBindingRecord {
  const ServerBindingRecord({
    required this.instanceId,
    required this.localBindingId,
    required this.lastBaseUrl,
    required this.boundAtMs,
    required this.catalogReconciled,
    required this.userId,
  });

  final String instanceId;
  final String localBindingId;
  final String lastBaseUrl;
  final int boundAtMs;
  final bool catalogReconciled;
  final int userId;
}

/// Owns the single `server_binding` row and the durable write fence.
///
/// Writers that apply server data or background results capture
/// [ServerBindingRecord.localBindingId] when their task starts and commit
/// through [runFenced], so a write that outlives a reset or re-bind is a
/// no-op instead of resurrecting data in the new store.
class ServerBindingRepository {
  ServerBindingRepository(
    this._db, {
    String Function()? newBindingId,
    int Function()? nowMs,
  }) : _newBindingId = newBindingId ?? _uuidV4,
       _nowMs = nowMs ?? _utcNowMs;

  final AppDatabase _db;
  final String Function() _newBindingId;
  final int Function() _nowMs;

  static String _uuidV4() => const Uuid().v4();
  static int _utcNowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

  Future<ServerBindingRecord?> current() async =>
      _toRecord(await _select().getSingleOrNull());

  /// Returns the binding row, creating one (fresh token) for [baseUrl] if
  /// none exists. An existing row is returned unchanged: its user and
  /// instance are never overwritten.
  Future<ServerBindingRecord> ensureBinding(
    String baseUrl, {
    required int userId,
    required String instanceId,
  }) {
    return _db.transaction(() async {
      final existing = await _select().getSingleOrNull();
      if (existing != null) return _toRecord(existing)!;
      await _db
          .into(_db.serverBinding)
          .insert(
            ServerBindingCompanion.insert(
              localBindingId: _newBindingId(),
              lastBaseUrl: baseUrl,
              boundAt: _nowMs(),
              userId: userId,
              instanceId: instanceId,
            ),
          );
      return _toRecord(await _select().getSingle())!;
    });
  }

  /// Records that the bound server answers at [baseUrl].
  Future<void> recordVerified(String token, {required String baseUrl}) =>
      runFenced(token, () async {
        await _db
            .update(_db.serverBinding)
            .write(ServerBindingCompanion(lastBaseUrl: Value(baseUrl)));
      });

  /// Sets `catalog_reconciled_at_binding`. Unfenced: must run inside the
  /// caller's [runFenced] body (catalog sync marks it with its final page).
  Future<void> markCatalogReconciledInTransaction() async {
    await _db
        .update(_db.serverBinding)
        .write(
          const ServerBindingCompanion(catalogReconciledAtBinding: Value(true)),
        );
  }

  /// Clears `catalog_reconciled_at_binding` (fenced): a server restored from
  /// a backup may reissue parent ids, so the local parents no longer match
  /// the server's until a reset.
  Future<void> clearCatalogReconciled(String token, {String? servedBy}) =>
      runFenced(token, servedBy: servedBy, () async {
        await _db
            .update(_db.serverBinding)
            .write(
              const ServerBindingCompanion(
                catalogReconciledAtBinding: Value(false),
              ),
            );
      });

  /// Logout's fence: mints a new `local_binding_id` and keeps
  /// every other column, so a late durable write from the old scope is a
  /// no-op while the local stores stay. Null (and nothing created) without
  /// a row.
  Future<ServerBindingRecord?> rotate() {
    return _db.transaction(() async {
      final existing = await _select().getSingleOrNull();
      if (existing == null) return null;
      await _db
          .update(_db.serverBinding)
          .write(
            ServerBindingCompanion(localBindingId: Value(_newBindingId())),
          );
      return _toRecord(await _select().getSingle());
    });
  }

  /// Deletes the binding row: the first step of a reset. Every token
  /// captured before this point is fenced from then on.
  Future<void> fence() => _db.delete(_db.serverBinding).go();

  /// Runs [body] in one Drift transaction that first asserts the binding row
  /// still carries [token]; otherwise throws [BindingFencedException] without
  /// running [body]. A throw from [body] rolls it back.
  ///
  /// With [servedBy] (the response's instance stamp) the same
  /// transaction then compares it with the bound instance id and throws
  /// [ServerInstanceChangedException] without running [body] on a mismatch.
  /// No check when [servedBy] is null (no stamp); a stamp never rebinds the
  /// row.
  Future<T> runFenced<T>(
    String token,
    Future<T> Function() body, {
    String? servedBy,
  }) {
    return _db.transaction(() async {
      final row = await _select().getSingleOrNull();
      if (row == null || row.localBindingId != token) {
        throw BindingFencedException(token);
      }
      _assertServedBy(row.instanceId, servedBy);
      return body();
    });
  }

  /// The instance-stamp check for `ApiClient.withInstanceCheck`: throws
  /// [ServerInstanceChangedException] when [servedBy] names another server
  /// than the bound one. No row: no check.
  Future<void> checkServedBy(String servedBy) async {
    final row = await _select().getSingleOrNull();
    if (row != null) _assertServedBy(row.instanceId, servedBy);
  }

  /// The header stamp's rule: lenient ([sameServerInstance]), since a proxy
  /// may reformat a header; no stamp means no check. The identity checks of
  /// the gate and the session are exact.
  static void _assertServedBy(String bound, String? servedBy) {
    if (servedBy != null && !sameServerInstance(servedBy, bound)) {
      throw ServerInstanceChangedException(
        boundInstanceId: bound,
        servedBy: servedBy,
      );
    }
  }

  SimpleSelectStatement<$ServerBindingTable, ServerBindingData> _select() =>
      _db.select(_db.serverBinding);

  static ServerBindingRecord? _toRecord(ServerBindingData? row) {
    if (row == null) return null;
    return ServerBindingRecord(
      instanceId: row.instanceId,
      localBindingId: row.localBindingId,
      lastBaseUrl: row.lastBaseUrl,
      boundAtMs: row.boundAt,
      catalogReconciled: row.catalogReconciledAtBinding,
      userId: row.userId,
    );
  }
}

extension SignedInRows on ServerBindingRepository {
  /// The rows [watch] gives for the current binding's token, live; [empty]
  /// once without a binding. Safe to listen to after the caller's `ref` is
  /// gone.
  Stream<T> watchForSignedIn<T>({
    required T empty,
    required Stream<T> Function(String token) watch,
  }) async* {
    final token = (await current())?.localBindingId;
    if (token == null) {
      yield empty;
      return;
    }
    yield* watch(token);
  }
}
