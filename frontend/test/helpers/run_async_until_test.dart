import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'run_async_until.dart';

/// A publisher the test drives by hand. It hands each new listener the
/// values of [initial] at once, inside the subscribe call, before the
/// unsubscribe function is returned (as Riverpod's `fireImmediately` does).
class _Publisher<T> {
  _Publisher({this.initial = const []});

  final List<T> initial;
  final listeners = <void Function(T value)>[];
  int unsubscribed = 0;

  void Function() subscribe(void Function(T value) onValue) {
    listeners.add(onValue);
    for (final value in initial) {
      onValue(value);
    }
    return () {
      unsubscribed++;
      listeners.remove(onValue);
    };
  }

  void emit(T value) {
    for (final listener in List.of(listeners)) {
      listener(value);
    }
  }
}

void main() {
  _matchTests();
  _errorTests();
  _endTests();
}

void _matchTests() {
  group('a wait for a value that matches', () {
    test('an initial value that matches ends the wait once and unsubscribes '
        'once the unsubscribe function exists', () async {
      final p = _Publisher<int>(initial: [5, 6]);
      final seen = <int>[];

      final got = await waitForEmission<int>(
        subscribe: p.subscribe,
        matches: (v) {
          seen.add(v);
          return v >= 5;
        },
      );

      expect(got, 5);
      expect(seen, [5]);
      expect(p.listeners, isEmpty);
      expect(p.unsubscribed, 1);
    });

    test('values that do not match are passed over; the first match ends the '
        'wait and no later value is looked at', () async {
      final p = _Publisher<int>(initial: [1]);
      final release = Completer<void>();
      unawaited(
        release.future.then((_) {
          p.emit(2);
          p.emit(3);
          p.emit(4);
        }),
      );
      final seen = <int>[];

      final got = waitForEmission<int>(
        subscribe: p.subscribe,
        matches: (v) {
          seen.add(v);
          return v == 3;
        },
      );
      expect(p.listeners, hasLength(1));
      release.complete();

      expect(await got, 3);
      expect(seen, [1, 2, 3]);
      expect(p.listeners, isEmpty);
      expect(p.unsubscribed, 1);
    });

    test('a value published inside the trigger is seen: the wait listens '
        'before it', () async {
      final p = _Publisher<String>();

      final got = await waitForEmission<String>(
        subscribe: p.subscribe,
        matches: (v) => v == 'sent',
        trigger: () {
          expect(p.listeners, hasLength(1));
          p.emit('sent');
        },
      );

      expect(got, 'sent');
      expect(p.listeners, isEmpty);
    });

    test(
      'a value published after the trigger has finished ends the wait',
      () async {
        final p = _Publisher<String>();
        final triggered = Completer<void>();

        final got = waitForEmission<String>(
          subscribe: p.subscribe,
          matches: (v) => v == 'b',
          trigger: triggered.complete,
        );
        await triggered.future;
        p.emit('a');
        expect(p.listeners, hasLength(1));
        p.emit('b');

        expect(await got, 'b');
        expect(p.listeners, isEmpty);
      },
    );
  });
}

void _errorTests() {
  group('a wait that fails', () {
    test('an error of the predicate fails the wait with its own stack and '
        'unsubscribes', () async {
      final p = _Publisher<int>(initial: [0]);
      final origin = StackTrace.current;
      final release = Completer<void>();
      unawaited(
        release.future.then((_) {
          p.emit(1);
          p.emit(2);
        }),
      );

      final got = waitForEmission<int>(
        subscribe: p.subscribe,
        matches: (v) {
          if (v == 2) {
            Error.throwWithStackTrace(StateError('bad value'), origin);
          }
          return false;
        },
      );
      release.complete();

      Object? error;
      StackTrace? stack;
      try {
        await got;
      } catch (e, s) {
        error = e;
        stack = s;
      }
      expect(
        error,
        isA<StateError>().having((e) => e.message, 'message', 'bad value'),
      );
      expect(stack.toString(), origin.toString());
      expect(p.listeners, isEmpty);
      expect(p.unsubscribed, 1);
    });

    test('an error of the trigger fails the wait with its own stack and '
        'unsubscribes', () async {
      final p = _Publisher<int>();
      final origin = StackTrace.current;
      final answered = Completer<void>();

      final got = waitForEmission<int>(
        subscribe: p.subscribe,
        matches: (v) => v == 1,
        trigger: () async {
          await answered.future;
          Error.throwWithStackTrace(StateError('not sent'), origin);
        },
      );
      expect(p.listeners, hasLength(1));
      answered.complete();

      Object? error;
      StackTrace? stack;
      try {
        await got;
      } catch (e, s) {
        error = e;
        stack = s;
      }
      expect(
        error,
        isA<StateError>().having((e) => e.message, 'message', 'not sent'),
      );
      expect(stack.toString(), origin.toString());
      expect(p.listeners, isEmpty);
      expect(p.unsubscribed, 1);
    });
  });
}

void _endTests() {
  group('a wait that no value ends', () {
    test('a wait that never matches is closed when the test ends', () async {
      final p = _Publisher<int>();
      // Added before the wait, so it runs after the wait's own tear-down.
      addTearDown(() {
        expect(p.listeners, isEmpty, reason: 'the wait still listens');
        expect(p.unsubscribed, 1);
      });

      unawaited(
        waitForEmission<int>(subscribe: p.subscribe, matches: (_) => false),
      );
      p.emit(1);

      expect(p.listeners, hasLength(1));
    });

    testWidgets('a wait that has run out of time listens no more', (
      tester,
    ) async {
      final p = _Publisher<int>();
      final failure = expectLater(
        waitForEmission<int>(subscribe: p.subscribe, matches: (_) => false),
        throwsA(isA<TestFailure>()),
      );

      await tester.pump(waitLimit);
      await failure;
      expect(p.listeners, isEmpty);
    });
  });
}
