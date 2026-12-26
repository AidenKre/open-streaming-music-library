// The live lists that belong to the signed-in person.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/repositories/server_binding_repository.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

void main() {
  test('without a sign-in the list is the empty value and nothing is '
      'watched', () async {
    final watched = <String>[];
    final rows = ServerBindingRepository(testDatabase()).watchForSignedIn(
      empty: const ['nobody'],
      watch: (token) {
        watched.add(token);
        return Stream.value(const ['a row']);
      },
    );

    expect(await rows.toList(), [
      ['nobody'],
    ]);
    expect(watched, isEmpty);
  });

  test('with a sign-in the list is what is watched for its token, each '
      'change and each error of it, and never the empty value', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db);
    final source = StreamController<List<String>>();
    final watched = <String>[];
    final rows = ServerBindingRepository(db).watchForSignedIn(
      empty: const ['nobody'],
      watch: (token) {
        watched.add(token);
        return source.stream;
      },
    );

    source
      ..add(['first'])
      ..add([])
      ..addError(StateError('the read failed'))
      ..add(['second']);
    unawaited(source.close());

    await expectLater(
      rows,
      emitsInOrder([
        ['first'],
        <String>[],
        emitsError(isStateError),
        ['second'],
        emitsDone,
      ]),
    );
    expect(watched, [token]);
  });
}
