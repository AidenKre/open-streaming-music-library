import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/services/run_or_tell.dart';

import '../helpers/logged_failures.dart';
import '../helpers/queued_toasts.dart';
import '../helpers/test_container.dart';

void main() {
  _successTests();
  _failureTests();
}

void _successTests() {
  group('runOrTell, an action that works', () {
    test('goes through, shows nothing and logs nothing', () async {
      final failures = LoggedFailures();
      final container = testContainer(overrides: [failures.override]);

      final wentThrough = await container.read(runOrTellProvider)(
        () async {},
        failure: 'Not done.',
      );

      expect(wentThrough, isTrue);
      expect(queuedToasts(container), isEmpty);
      expect(failures.lines, isEmpty);
    });
  });
}

void _failureTests() {
  final error = StateError('/music/Ann/Moth.flac');
  group('runOrTell, an action that throws', () {
    for (final (name, action) in <(String, Future<void> Function())>[
      ('before it waits', () => throw error),
      (
        'after it has waited',
        () async {
          await null;
          throw error;
        },
      ),
    ]) {
      test('$name is told once, and logged once without its text', () async {
        final failures = LoggedFailures();
        final container = testContainer(overrides: [failures.override]);

        final wentThrough = await container.read(runOrTellProvider)(
          action,
          failure: 'Not done.',
        );

        expect(wentThrough, isFalse);
        expect(queuedToasts(container), const [ToastMessage('Not done.')]);
        expect(failures.lines, ['Not done. StateError']);
        expect(
          failures.stacks.single.toString(),
          contains('run_or_tell_test.dart'),
        );
      });
    }
  });
}
