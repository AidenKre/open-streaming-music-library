import 'package:frontend/database/database.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What happens to the upload and deletion records of an ended sign-in.
/// A log-out that keeps them adds their token to a list
/// ([keepForNextLogin]); the same user's next login or resume takes those rows
/// over ([takeOver]) and removes every other leftover. Settings' log-out
/// removes them ([removeAllBut]); a reset wipes them. Rows of another token
/// are fenced: the managers never read or send them, though the loss counts
/// and the reset sheets do read them. Local only; nothing on the server
/// changes. The digests this device remembered for files it read (the digest
/// cache) go with the records.
class DeadSignInRecords {
  DeadSignInRecords({
    required AppDatabase db,
    required ServerBindingRepository binding,
    Future<SharedPreferences> Function()? prefs,
  }) : _db = db,
       _binding = binding,
       _prefs = prefs ?? SharedPreferences.getInstance;

  /// The preference listing the tokens whose records a log-out kept. The
  /// preferences wipe of a reset clears it.
  static const keptTokensKey = 'keptSignInTokens';

  /// The tables that hold the records of a sign-in. [takeOver] and
  /// [removeAllBut] both go through this one list. A run belongs with its
  /// intents.
  static const tables = <String>[
    'upload_intents',
    'durable_submissions',
    'upload_runs',
    'upload_digest_cache',
  ];

  final AppDatabase _db;
  final ServerBindingRepository _binding;
  final Future<SharedPreferences> Function() _prefs;

  /// Adds [token] to the kept tokens whose records the next same-user login
  /// takes over. No row moves here: every kept token is listed, so the
  /// take-over finds the rows of each. If the list cannot be saved, the error
  /// reaches the caller.
  Future<void> keepForNextLogin(String token) async {
    final prefs = await _prefs();
    final kept = _keptTokens(prefs);
    if (!kept.contains(token)) kept.add(token);
    if (!await prefs.setStringList(keptTokensKey, kept)) {
      throw StateError('kept sign-in tokens could not be saved');
    }
  }

  /// The tokens whose records a log-out kept and no take-over has moved yet.
  Future<List<String>> keptTokens() async => _keptTokens(await _prefs());

  List<String> _keptTokens(SharedPreferences prefs) => [
    ...?prefs.getStringList(keptTokensKey),
  ];

  /// Gives every row of [tables] of token [from] to token [to], changing
  /// only `local_binding_id`. Runs inside the caller's fenced transaction.
  Future<void> _moveRows(String from, String to) async {
    for (final table in tables) {
      // The digest cache's key is (binding, path): two kept tokens can hold
      // the same path, and the moved row replaces the other (both describe
      // the same file on this device; the shortcut checks length and time).
      final or = table == 'upload_digest_cache' ? ' OR REPLACE' : '';
      await _db.customStatement(
        'UPDATE$or $table SET local_binding_id = ? WHERE local_binding_id = ?',
        [to, from],
      );
    }
  }

  /// Forgets the kept tokens (the records are being discarded).
  Future<void> forgetKept() async {
    final prefs = await _prefs();
    if (!await prefs.remove(keptTokensKey)) {
      throw StateError('kept sign-in tokens could not be removed');
    }
  }

  /// Deletes every row of [tables] not of [currentToken], in one fenced
  /// transaction (a stale token throws `BindingFencedException` and deletes
  /// nothing). Only uploads and
  /// deletions write `durable_submissions`.
  Future<void> removeAllBut(String currentToken) =>
      _binding.runFenced(currentToken, () => _deleteAllBut(currentToken));

  /// Runs inside the caller's fenced transaction.
  Future<void> _deleteAllBut(String token) async {
    for (final table in tables) {
      await _db.customStatement(
        'DELETE FROM $table WHERE local_binding_id <> ?',
        [token],
      );
    }
  }

  /// In one fenced transaction: gives the rows of every kept token (other
  /// than [currentToken]) to [currentToken], changing only
  /// `local_binding_id`, then deletes every row still of another token
  /// (discarded records, older leftovers). Then forgets the kept tokens.
  /// Idempotent.
  Future<void> takeOver(String currentToken) async {
    final prefs = await _prefs();
    final kept = _keptTokens(prefs);
    await _binding.runFenced(currentToken, () async {
      for (final token in kept) {
        if (token != currentToken) await _moveRows(token, currentToken);
      }
      await _deleteAllBut(currentToken);
    });
    if (kept.isNotEmpty) await forgetKept();
  }
}

final deadSignInRecordsProvider = Provider<DeadSignInRecords>(
  (ref) => DeadSignInRecords(
    db: ref.read(databaseProvider),
    binding: ref.read(serverBindingRepositoryProvider),
    prefs: () => ref.read(sharedPreferencesProvider.future),
  ),
);
