// The digests this device remembers for files it read for an upload: one
// row per binding and path, local only, never sent and never logged. Every
// write asserts the binding inside its transaction (a write under a stale
// binding throws BindingFencedException and writes nothing), and every read
// is for one binding. Model code: imports nothing from `ui/`.
import 'package:drift/drift.dart'
    show BooleanExpressionOperators, ComparableExpr;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/clock.dart';

/// How long a remembered digest is kept after its hash (the daily pruning
/// pass removes older rows): long enough that adding a folder again months
/// later does not read it again.
const uploadDigestCacheRetention = Duration(days: 365);

class UploadDigestCacheStore {
  UploadDigestCacheStore({
    required AppDatabase db,
    required ServerBindingRepository binding,
    required Clock clock,
  }) : _db = db,
       _binding = binding,
       _clock = clock;

  final AppDatabase _db;
  final ServerBindingRepository _binding;
  final Clock _clock;

  /// The digest remembered for [sourcePath] in this binding when its length
  /// and modification time are [length] and [mtimeMs]; null otherwise. One
  /// read through the primary key, no fence (a read).
  Future<({String sha256, int length})?> find(
    String bindingToken,
    String sourcePath, {
    required int length,
    required int mtimeMs,
  }) async {
    final row =
        await (_db.select(_db.uploadDigestCache)..where(
              (t) =>
                  t.localBindingId.equals(bindingToken) &
                  t.sourcePath.equals(sourcePath),
            ))
            .getSingleOrNull();
    if (row == null || row.byteLength != length || row.mtimeMs != mtimeMs) {
      return null;
    }
    return (sha256: row.sha256, length: row.byteLength);
  }

  /// Remembers (inserts or replaces) the digest of [sourcePath], with
  /// `hashed_at` now, in one fenced transaction: a stale token throws
  /// BindingFencedException and writes nothing.
  Future<void> remember(
    String bindingToken, {
    required String sourcePath,
    required int length,
    required int mtimeMs,
    required String sha256,
  }) => _binding.runFenced(bindingToken, () async {
    await _db
        .into(_db.uploadDigestCache)
        .insertOnConflictUpdate(
          UploadDigestCacheCompanion.insert(
            localBindingId: bindingToken,
            sourcePath: sourcePath,
            byteLength: length,
            mtimeMs: mtimeMs,
            sha256: sha256,
            hashedAt: _clock.nowUtcMs(),
          ),
        );
  });

  /// Deletes this binding's rows hashed before [hashedBeforeMs], in one
  /// fenced transaction; returns how many.
  Future<int> pruneHashedBefore(String bindingToken, int hashedBeforeMs) =>
      _binding.runFenced(
        bindingToken,
        () =>
            (_db.delete(_db.uploadDigestCache)..where(
                  (t) =>
                      t.localBindingId.equals(bindingToken) &
                      t.hashedAt.isSmallerThanValue(hashedBeforeMs),
                ))
                .go(),
      );
}

final uploadDigestCacheStoreProvider = Provider<UploadDigestCacheStore>(
  (ref) => UploadDigestCacheStore(
    db: ref.read(databaseProvider),
    binding: ref.read(serverBindingRepositoryProvider),
    clock: ref.read(clockProvider),
  ),
);
