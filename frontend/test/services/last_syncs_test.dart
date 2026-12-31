import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_clock.dart';
import '../helpers/server_binding.dart';
import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

final _firstEnd = DateTime.utc(2026, 3, 4, 5, 6, 7);
final _secondEnd = DateTime.utc(2026, 3, 4, 6, 6, 7);

late FakeClock _clock;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _clock = FakeClock(startUtcMs: _firstEnd.millisecondsSinceEpoch);
  });

  _timeTests();
  _listenTests();
  _resetTests();
  _unreadableTests();
}

ProviderContainer _scope() => testContainer(clock: _clock);

SyncRun _start(ProviderContainer scope, SyncJob job) =>
    scope.read(lastSyncsProvider.notifier).start(job);

Future<LastSyncs> _known(ProviderContainer scope) =>
    scope.read(lastSyncsProvider.future);

/// The scope of the next start of the app, which has only what is stored.
Future<ProviderContainer> _restart(ProviderContainer scope) async {
  scope.dispose();
  await (await SharedPreferences.getInstance()).reload();
  return _scope();
}

void _timeTests() {
  test('each job has the time of its own last good end, live', () async {
    final scope = _scope();
    final shown = <LastSyncs>[];
    scope.listen(lastSyncsProvider, (_, next) {
      if (next.value case final known?) shown.add(known);
    });
    expect(await _known(scope), LastSyncs());
    shown.clear();

    await _start(scope, SyncJob.library).endedWell();
    final check = _start(scope, SyncJob.downloadCheck);
    _clock.advance(const Duration(hours: 1));
    await check.endedWell();

    expect(shown, [
      LastSyncs(endedAt: {SyncJob.library: _firstEnd}),
      LastSyncs(
        endedAt: {
          SyncJob.library: _firstEnd,
          SyncJob.downloadCheck: _secondEnd,
        },
      ),
    ]);
  });

  test('the times and the listens sent are there after a restart', () async {
    final before = _scope();
    await _start(before, SyncJob.library).endedWell();
    final history = _start(before, SyncJob.history);
    await history.listensSent(8);
    _clock.advance(const Duration(hours: 1));
    await history.endedWell();

    expect(
      await _known(await _restart(before)),
      LastSyncs(
        endedAt: {SyncJob.library: _firstEnd, SyncJob.history: _secondEnd},
        listensSent: 8,
      ),
    );
  });
}

void _listenTests() {
  test('listens sent by a run without a good end count for the next one, '
      'also after a restart', () async {
    final before = _scope();
    await _start(before, SyncJob.history).listensSent(3);
    expect(await _known(before), LastSyncs());

    final after = await _restart(before);
    final run = _start(after, SyncJob.history);
    await run.listensSent(2);
    await run.endedWell();

    expect((await _known(after)).listensSent, 5);
  });

  test('every listen sent counts for exactly one good end, however close the '
      'reports are', () async {
    final scope = _scope();
    final counts = <int?>[];
    scope.listen(lastSyncsProvider, (_, next) {
      if (next.value case final known?) counts.add(known.listensSent);
    });
    await _known(scope);
    counts.clear();
    final run = _start(scope, SyncJob.history);

    await Future.wait([
      for (final sent in [2, 3, null, null, 1, null, 4, 5, 6, null])
        if (sent == null)
          Future.sync(() {
            _clock.advance(const Duration(minutes: 1));
            return run.endedWell();
          })
        else
          run.listensSent(sent),
    ]);

    expect(counts, [5, 0, 1, 15]);
  });
}

void _resetTests() {
  test('a local reset removes the times and the listens, and a run it '
      'overtook writes none after it', () async {
    final db = testDatabase();
    await seedTestBinding(db);
    final scope = testContainer(
      db: db,
      clock: _clock,
      offline: true,
      overrides: [
        ...sessionOverrides(
          quiescables: const [],
          resettables: [ClearPrefsWipe(keepMarker: true)],
        ),
      ],
    );
    await _start(scope, SyncJob.library).endedWell();
    final history = _start(scope, SyncJob.history);
    await history.listensSent(4);
    await history.endedWell();
    await history.listensSent(9);
    final overtaken = _start(scope, SyncJob.downloadCheck);

    await scope.read(localResetServiceProvider).reset();
    await overtaken.endedWell();
    await history.listensSent(1);

    final fresh = await _restart(scope);
    expect(await _known(fresh), LastSyncs());
    await _start(fresh, SyncJob.history).endedWell();
    expect((await _known(fresh)).listensSent, 0);
  });
}

void _unreadableTests() {
  test('a stored time that is no number is unknown, the others stay', () async {
    SharedPreferences.setMockInitialValues({
      'lastSync.library': 'yesterday',
      'lastSync.downloadCheck': _firstEnd.millisecondsSinceEpoch,
    });

    expect(
      await _known(_scope()),
      LastSyncs(endedAt: {SyncJob.downloadCheck: _firstEnd}),
    );
  });

  test('preferences that cannot be read fail no job', () async {
    final scope = testContainer(
      clock: _clock,
      overrides: [
        sharedPreferencesProvider.overrideWith(
          (_) async => throw StateError('unreadable'),
        ),
      ],
    );
    final run = _start(scope, SyncJob.history);

    await run.listensSent(1);
    await run.endedWell();

    expect(scope.read(lastSyncsProvider).value, isNull);
  });
}
