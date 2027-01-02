import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:frontend/services/session_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/refusing_remove_prefs.dart';
import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';

/// What the reset did, in order.
final _log = <String>[];

class _Offline extends TestOffline {
  _Offline(super.initial);
  @override
  void cancelOfflinePolling() {
    _log.add('health check cancelled');
    super.cancelOfflinePolling();
  }
}

class _Binding extends ServerBindingRepository {
  _Binding(super.db);
  @override
  Future<void> fence() {
    _log.add('fence');
    return super.fence();
  }
}

RecordingWipe _step(String name) => RecordingWipe(name, _log);

RecordingWipe _brokenStep(String name) =>
    RecordingWipe(name, _log, onReset: () async => throw StateError(name));

ProviderContainer _scope(
  List<LocalResettable> steps, {
  SharedPreferences? preferences,
  bool offline = true,
  Future<void> Function()? whileStopping,
}) {
  final db = testDatabase();
  return testContainer(
    db: db,
    overrides: [
      offlineModeProvider.overrideWith(() => _Offline(offline)),
      serverBindingRepositoryProvider.overrideWithValue(_Binding(db)),
      ...sessionOverrides(
        quiescables: [
          RecordingQuiescable('playback', _log, onQuiesce: whileStopping),
        ],
        resettables: steps,
      ),
      if (preferences != null)
        sharedPreferencesProvider.overrideWith((_) async => preferences),
      sessionEventLogProvider.overrideWithValue(_log.add),
    ],
  );
}

void _stepOrder() {
  test('the steps run from the top of the list to its end, also past one '
      'that failed, and every failure is reported', () async {
    final steps = [
      _brokenStep('songs'),
      _step('covers'),
      _brokenStep('rows'),
      _step('answers'),
    ];

    final error = await _scope(steps)
        .read(localResetServiceProvider)
        .reset()
        .then<Object?>((_) => null, onError: (Object e) => e);

    expect(_log.where((line) => line.startsWith('wipe:')), [
      'wipe:songs',
      'wipe:covers',
      'wipe:rows',
      'wipe:answers',
    ]);
    expect(
      (error! as LocalResetException).failures.map(
        (f) => (f.kind, f.participant),
      ),
      [(ResetFailureKind.wipe, steps[0]), (ResetFailureKind.wipe, steps[2])],
    );
  });
}

void _healthCheck() {
  test(
    'a reset cancels the offline health check before anything else',
    () async {
      await _scope([_step('rows')]).read(localResetServiceProvider).reset();
      expect(_log, [
        'health check cancelled',
        'fence',
        'quiesce:playback',
        'health check cancelled',
        'wipe:rows',
      ]);
    },
  );

  test('a health check that a failed request started while work stopped is '
      'cancelled before the wipe', () async {
    late final ProviderContainer c;
    c = _scope(
      [_step('rows')],
      offline: false,
      whileStopping: () async {
        c.read(offlineModeProvider.notifier).enterOffline();
        _log.add('request failed');
      },
    );

    await c.read(localResetServiceProvider).reset();

    expect(
      _log,
      containsAllInOrder([
        'request failed',
        'health check cancelled',
        'wipe:rows',
      ]),
    );
    expect(c.read(offlineModeProvider), isTrue);
  });

  test('finishing a pending reset cancels it first too', () async {
    await _scope([
      _step('rows'),
    ]).read(localResetServiceProvider).completePendingReset();
    expect(_log, [
      'health check cancelled',
      'fence',
      'health check cancelled',
      'wipe:rows',
    ]);
  });
}

void _keptMark() {
  test('a mark that could not be cleared is its own kind of failure, in the '
      'session log too', () async {
    final preferences = RefusingRemovePrefs(
      await SharedPreferences.getInstance(),
      refuse: LocalResetService.resetPendingKey,
    );
    final c = _scope([_step('rows')], preferences: preferences);

    final failure = await c.read(sessionServiceProvider).resetLocalData();

    expect(failure!.failures.map((f) => f.kind), [ResetFailureKind.marker]);
    expect(
      _log.last,
      'Reset step failed: step=LocalResetService kind=marker error=StateError',
    );
  });
}

void main() {
  setUp(() {
    _log.clear();
    SharedPreferences.setMockInitialValues({});
  });

  group('the order of the steps', _stepOrder);
  group('the offline health check', _healthCheck);
  group('the mark of a started reset', _keptMark);
}
