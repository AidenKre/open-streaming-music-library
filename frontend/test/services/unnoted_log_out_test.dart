// A log-out that keeps the unsent uploads and deletions notes its token, so
// that the next login takes its records over. These are the log-outs whose
// note cannot be written.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/dead_sign_in_records.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_secure_backend.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_database.dart';

/// The list of kept tokens can be neither added to nor removed.
class _UnwritableNote extends DeadSignInRecords {
  _UnwritableNote(AppDatabase db)
    : super(db: db, binding: ServerBindingRepository(db));
  @override
  Future<void> keepForNextLogin(String token) async =>
      throw StateError('kept sign-in tokens could not be saved');
  @override
  Future<void> forgetKept() async =>
      throw StateError('kept sign-in tokens could not be removed');
}

void main() {
  _unwritableNoteTests();
}

void _unwritableNoteTests() {
  test('a kept token that cannot be noted stays the current one, so the next '
      'login has its records; a discard still changes it', () async {
    SharedPreferences.setMockInitialValues({});
    final db = testDatabase();
    final token = await seedTestBinding(db);
    await db.customStatement(
      'INSERT INTO upload_intents (item_uuid, batch_uuid, selection_index, '
      'display_name, last_state, local_binding_id, created_at, updated_at) '
      "VALUES ('u', 'b', 0, 'a.flac', 'allocated', ?, 1, 1)",
      [token],
    );
    final note = _UnwritableNote(db);
    final credentials = TestCredentialStore(secure: FakeSecureBackend());
    await credentials.save(testCredentials);
    final app = testContainer(
      db: db,
      offline: true,
      overrides: [
        localQuiescablesProvider.overrideWithValue(const []),
        credentialStoreProvider.overrideWithValue(credentials),
        deadSignInRecordsProvider.overrideWithValue(note),
      ],
    );
    final reset = app.read(localResetServiceProvider);
    Future<String> current() async =>
        (await ServerBindingRepository(db).current())!.localBindingId;

    await reset.signOut(keepUnsent: true);

    expect(await credentials.read(), isNull, reason: 'logged out all the same');
    expect(await current(), token);
    await note.takeOver(await current());
    final kept = await db
        .customSelect('SELECT local_binding_id AS t FROM upload_intents')
        .get();
    expect([for (final row in kept) row.read<String>('t')], [token]);

    await reset.signOut();
    expect(await current(), isNot(token));
  });
}
