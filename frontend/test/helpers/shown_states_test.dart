import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:riverpod/riverpod.dart';

import 'run_async_until.dart';
import 'shown_states.dart';
import 'test_container.dart';

final _count = NotifierProvider<_Count, int>(_Count.new, name: 'count');

class _Count extends Notifier<int> {
  @override
  int build() => 0;

  void set(int value) => state = value;
}

class _Row extends ValueEqual {
  const _Row(this.title, this.tags);

  final String? title;
  final List<_Tag> tags;

  @override
  List<Object?> get fields => [title, tags];
}

class _Tag extends ValueEqual {
  const _Tag(this.name);

  final String name;

  @override
  List<Object?> get fields => [name];
}

/// The failure of a wait for [_count] that ended at [last].
Matcher _stayedAt(String last) => failsWith(
  allOf(
    startsWith('Waited 10 s for a state of '),
    contains('count'),
    endsWith('. It stayed at $last'),
  ),
);

void main() {
  _limitTests();
  _matchTests();
  _errorTests();
}

void _limitTests() {
  group('a state that never comes', () {
    testWidgets('fails at the limit, not before, naming the provider and the '
        'last state it had', (tester) async {
      final container = testContainer();
      var failed = false;
      final wait = container.shows(_count, (count) => count == 9);
      unawaited(wait.then((_) {}, onError: (Object _) => failed = true));
      final failure = expectLater(wait, _stayedAt('2'));
      container.read(_count.notifier)
        ..set(1)
        ..set(2);

      await tester.pump(const Duration(milliseconds: 9999));
      expect(failed, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      await failure;
    });

    testWidgets('writes the fields of a state, also of those inside it', (
      tester,
    ) async {
      final row = Provider((_) => const _Row(null, [_Tag('b'), _Tag('a')]));
      final failure = expectLater(
        testContainer().shows(row, (_) => false),
        failsWith(endsWith('It stayed at _Row[null, [_Tag[b], _Tag[a]]]')),
      );

      await tester.pump(const Duration(seconds: 10));
      await failure;
    });

    testWidgets('writes the fields of the states in a map', (tester) async {
      final tags = Provider((_) => const {'first': _Tag('b')});
      final failure = expectLater(
        testContainer().shows(tags, (_) => false),
        failsWith(endsWith('It stayed at {first: _Tag[b]}')),
      );

      await tester.pump(const Duration(seconds: 10));
      await failure;
    });

    testWidgets('is written as the caller describes it', (tester) async {
      final failure = expectLater(
        testContainer().shows(
          _count,
          (_) => false,
          describe: (count) => '$count songs',
        ),
        _stayedAt('0 songs'),
      );

      await tester.pump(const Duration(seconds: 10));
      await failure;
    });

    testWidgets('of another signal says that it showed nothing', (
      tester,
    ) async {
      final failure = expectLater(
        waitForEmission<int>(subscribe: (_) => () {}, matches: (_) => true),
        failsWith('Waited 10 s for a matching int. It stayed at nothing'),
      );

      await tester.pump(const Duration(seconds: 10));
      await failure;
    });
  });
}

void _matchTests() {
  group('the first state that matches', () {
    testWidgets('may be the one shown now or a later one, and leaves no limit '
        'running', (tester) async {
      final container = testContainer();

      expect(await container.shows(_count, (count) => count == 0), 0);
      final later = container.shows(_count, (count) => count == 2);
      container.read(_count.notifier).set(2);

      expect(await later, 2);
    });

    test('with only changes, is not the one shown now', () async {
      final container = testContainer();
      container.read(_count.notifier).set(1);

      final got = await container.shows(
        _count,
        (count) => count > 0,
        trigger: () => container.read(_count.notifier).set(2),
        onlyChanges: true,
      );

      expect(got, 2);
    });
  });
}

void _errorTests() {
  group('a provider that ends in an error', () {
    test('at the start fails the wait at once with that error', () async {
      final broken = Provider<int>((_) => throw StateError('no database'));

      await expectLater(
        testContainer().shows(broken, (_) => true),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'no database'),
        ),
      );
    });

    testWidgets('leaves no limit running', (tester) async {
      final broken = Provider<int>((_) => throw StateError('no database'));

      await expectLater(
        testContainer().shows(broken, (_) => true),
        throwsStateError,
      );
    });

    test('while waited for fails the wait with that error', () async {
      final container = testContainer();
      final checked = Provider<int>((ref) {
        final count = ref.watch(_count);
        if (count > 0) throw StateError('too many: $count');
        return count;
      });

      await expectLater(
        container.shows(
          checked,
          (count) => count == 5,
          trigger: () => container.read(_count.notifier).set(3),
        ),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'too many: 3'),
        ),
      );
    });
  });
}
