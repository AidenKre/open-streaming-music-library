// The shared fresh test database: each call is its own database, an
// interceptor sees every statement once, the close registered at creation
// runs after teardowns registered later, and a second close shares the
// first one's result.
import 'package:drift/drift.dart'
    show QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';

import 'server_binding.dart';
import 'test_database.dart';

class _CountingSelects extends QueryInterceptor {
  int marked = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (statement.contains('41 AS marker')) marked++;
    return super.runSelect(executor, statement, args);
  }
}

Future<int> _bindings(AppDatabase db) async =>
    (await db
            .customSelect('SELECT COUNT(*) AS n FROM server_binding')
            .getSingle())
        .read<int>('n');

Future<bool> _answers(AppDatabase db) async {
  try {
    await db.customSelect('SELECT 1').get();
    return true;
  } catch (_) {
    return false;
  }
}

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  test('two databases in one case hold their own rows', () async {
    final a = testDatabase();
    final b = testDatabase();

    await seedTestBinding(a);

    expect(await _bindings(a), 1);
    expect(await _bindings(b), 0);
  });

  test('the interceptor sees a statement once', () async {
    final counting = _CountingSelects();
    final db = testDatabase(interceptor: counting);

    await db.customSelect('SELECT 41 AS marker').get();

    expect(counting.marked, 1);
  });

  group('cleanup order', () {
    late AppDatabase closed;
    late AppDatabase kept;
    late bool openInLaterTeardown;

    test('a later teardown still finds the database open', () async {
      closed = testDatabase();
      kept = testDatabase(closeAtEnd: false);
      addTearDown(() async {
        openInLaterTeardown = await _answers(closed);
      });
    });

    test(
      'the registered close ran after it; closeAtEnd false did not',
      () async {
        expect(openInLaterTeardown, isTrue);
        expect(await _answers(closed), isFalse);
        expect(await _answers(kept), isTrue);
        await kept.close();
      },
    );
  });

  test(
    'closing twice shares one result, also when both are in flight',
    () async {
      final db = testDatabase();

      final first = db.close();
      final second = db.close();

      expect(identical(first, second), isTrue);
      await Future.wait([first, second]);
      expect(identical(db.close(), first), isTrue);
      await db.close();
    },
  );
}
