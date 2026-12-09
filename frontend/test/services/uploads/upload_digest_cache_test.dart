// The digests this device remembers for files read for an upload: one row per
// binding and path, found only while the file's length and modification time
// are unchanged; every write asserts the binding inside its transaction. Rows
// are also read and written through raw SQL, independently of the store.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_digest_cache.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';

void main() {
  late AppDatabase db;
  late ServerBindingRepository binding;
  late FakeClock clock;
  late UploadDigestCacheStore store;
  late String token;

  final digestA = 'ab' * 32;
  final digestB = 'cd' * 32;

  Future<List<Map<String, Object?>>> rawRows() async => [
    for (final r
        in await db
            .customSelect(
              'SELECT * FROM upload_digest_cache '
              'ORDER BY local_binding_id, source_path',
            )
            .get())
      r.data,
  ];

  Future<int> rowCount() async =>
      (await db
              .customSelect('SELECT COUNT(*) AS n FROM upload_digest_cache')
              .getSingle())
          .read<int>('n');

  setUp(() async {
    db = testDatabase();
    binding = ServerBindingRepository(db);
    clock = FakeClock(startUtcMs: 5000);
    token = await seedTestBinding(db, reconciled: true);
    store = UploadDigestCacheStore(db: db, binding: binding, clock: clock);
  });

  tearDown(() => db.close());

  test('a remembered digest is found only for the same path, length and '
      'modification time, in the same binding', () async {
    await store.remember(
      token,
      sourcePath: '/m/a.flac',
      length: 3,
      mtimeMs: 1000,
      sha256: digestA,
    );

    expect(await store.find(token, '/m/a.flac', length: 3, mtimeMs: 1000), (
      sha256: digestA,
      length: 3,
    ));
    expect(
      await store.find(token, '/m/a.flac', length: 4, mtimeMs: 1000),
      isNull,
    );
    expect(
      await store.find(token, '/m/a.flac', length: 3, mtimeMs: 1001),
      isNull,
    );
    expect(
      await store.find(token, '/m/b.flac', length: 3, mtimeMs: 1000),
      isNull,
    );
    expect(
      await store.find('another-token', '/m/a.flac', length: 3, mtimeMs: 1000),
      isNull,
    );
  });

  test('a second hash of the same path replaces its row', () async {
    await store.remember(
      token,
      sourcePath: '/m/a.flac',
      length: 3,
      mtimeMs: 1000,
      sha256: digestA,
    );
    clock.advance(const Duration(seconds: 7));
    await store.remember(
      token,
      sourcePath: '/m/a.flac',
      length: 5,
      mtimeMs: 2000,
      sha256: digestB,
    );

    expect(await rowCount(), 1);
    expect(await store.find(token, '/m/a.flac', length: 5, mtimeMs: 2000), (
      sha256: digestB,
      length: 5,
    ));
    expect(
      await store.find(token, '/m/a.flac', length: 3, mtimeMs: 1000),
      isNull,
    );
    expect((await rawRows()).single['hashed_at'], 12000);
  });

  test(
    'pruning removes only this binding\'s rows hashed before the cut',
    () async {
      await store.remember(
        token,
        sourcePath: '/m/old.flac',
        length: 1,
        mtimeMs: 10,
        sha256: digestA,
      );
      clock.advance(const Duration(seconds: 1)); // 6000
      await store.remember(
        token,
        sourcePath: '/m/at.flac',
        length: 2,
        mtimeMs: 20,
        sha256: digestA,
      );
      clock.advance(const Duration(seconds: 1)); // 7000
      await store.remember(
        token,
        sourcePath: '/m/new.flac',
        length: 3,
        mtimeMs: 30,
        sha256: digestB,
      );
      await db.customStatement(
        'INSERT INTO upload_digest_cache (local_binding_id, source_path, '
        'byte_length, mtime_ms, sha256, hashed_at) '
        "VALUES ('other-binding', '/m/old.flac', 1, 10, '$digestA', 1)",
      );

      expect(await store.pruneHashedBefore(token, 6000), 1);

      expect(
        [
          for (final r in await rawRows())
            (r['local_binding_id'], r['source_path']),
        ],
        unorderedEquals([
          ('other-binding', '/m/old.flac'),
          (token, '/m/at.flac'),
          (token, '/m/new.flac'),
        ]),
      );
    },
  );

  test(
    'remember under a token from before a reset throws and writes nothing',
    () async {
      await store.remember(
        token,
        sourcePath: '/m/a.flac',
        length: 3,
        mtimeMs: 1000,
        sha256: digestA,
      );
      final before = await rawRows();
      await binding.rotate();
      clock.advance(const Duration(seconds: 1));

      await expectLater(
        store.remember(
          token,
          sourcePath: '/m/a.flac',
          length: 4,
          mtimeMs: 2000,
          sha256: digestB,
        ),
        throwsA(isA<BindingFencedException>()),
      );
      await expectLater(
        store.remember(
          token,
          sourcePath: '/m/b.flac',
          length: 4,
          mtimeMs: 2000,
          sha256: digestB,
        ),
        throwsA(isA<BindingFencedException>()),
      );

      expect(await rawRows(), before);
    },
  );
}
