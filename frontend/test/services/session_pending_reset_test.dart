// A reset that never finished its wipe leaves a marker in the device's
// preferences; launch, connect and sign-in finish it before anything binds. Two
// different faults can happen there:
//  * asking whether a reset is pending fails (the preferences store cannot
//    be read): that is not a reset that could not finish. Launch lands on
//    the launch-fault screen; connect and sign-in refuse with their own
//    sentence. Nothing proceeds, so a pending reset is never skipped: the
//    marker is untouched and the next attempt asks again;
//  * finishing a pending reset fails: today's sentence, without the raw
//    error; the steps that failed and the reason go to the session event log
//    as fixed names. The marker is kept, so the next launch, connect or
//    sign-in finishes it.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../features/auth/auth_harness.dart' show launched;
import '../helpers/no_server_api.dart';
import '../helpers/server_binding.dart';
import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_database.dart';

/// The raw text of every fault below: it must never reach a screen or the
/// session event log.
const _raw = 'disk I/O error at /Users/someone/Library/prefs.plist';

/// The real preferences, except that reading the reset marker throws (the
/// platform store cannot be read).
class _MarkerUnreadablePrefs implements SharedPreferences {
  _MarkerUnreadablePrefs(this._real);
  final SharedPreferences _real;
  @override
  Object? get(String key) => _real.get(key);
  @override
  bool? getBool(String key) => _real.getBool(key);
  @override
  Future<bool> setBool(String key, bool value) => _real.setBool(key, value);
  @override
  String? getString(String key) => _real.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      _real.setString(key, value);
  @override
  Set<String> getKeys() => _real.getKeys();
  @override
  bool containsKey(String key) => key == LocalResetService.resetPendingKey
      ? throw StateError(_raw)
      : _real.containsKey(key);
  @override
  Future<bool> remove(String key) => _real.remove(key);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The database is of another schema version: the fence is refused,
/// and so is the fresh database that should replace the file.
class _RefusedFence extends ServerBindingRepository {
  _RefusedFence(super.db);
  @override
  Future<void> fence() async => throw DatabaseVersionRefused(8, 1);
}

/// A database whose refused file could not be replaced: discarding it
/// leaves it as it was.
class _RefusedFileKept extends AppDatabase {
  _RefusedFileKept() : super(memoryExecutor());
  @override
  Future<void> discardRefusedFile() async {}
}

const _notFinished =
    'An earlier reset could not finish clearing local data, '
    'so no server can be connected yet. Connecting tries again.';

/// How a pending reset can fail to finish, and the log's line of the step that
/// failed there.
const _failedSteps = {
  'fence_failed':
      'step=LocalResetService kind=fence error=LocalResetAbortedException',
  'database_wipe_failed': 'step=FailingDbWipe kind=wipe error=StateError',
  'wipe_failed': 'step=RecordingWipe kind=wipe error=StateError',
  'marker_not_cleared': 'step=LocalResetService kind=marker error=StateError',
};

List<String> _linesOf(String reason) => [
  'Reset step failed: ${_failedSteps[reason]}',
  'Pending reset not finished: reason=$reason',
];

/// Shown when connect or sign-in could not read whether an earlier reset is
/// still pending.
const _settingsUnreadable = "This device's saved settings could not be read.";

void _downloadsStep() {
  test('launch logs the step that deletes the downloads, and every other that '
      'failed, when a pending reset cannot be finished', () async {
    SharedPreferences.setMockInitialValues({
      LocalResetService.resetPendingKey: true,
    });
    final db = testDatabase();
    final api = noServerApi();
    final downloads = DownloadManager(
      db: db,
      coverArtStore: LocalCoverArtStore(Directory('/nowhere'), api),
      directoryProvider: () async => throw StateError(_raw),
      apiClient: api,
    );
    addTearDown(downloads.dispose);
    final lines = <String>[];
    final c = testContainer(
      db: db,
      overrides: [
        ...sessionOverrides(
          resettables: [downloads, FailingDbWipe(ArgumentError(_raw))],
        ),
        sessionEventLogProvider.overrideWithValue(lines.add),
      ],
    );

    final start = await c.read(sessionServiceProvider).resumeSavedSession();

    expect(start.error, _notFinished);
    expect(lines, [
      'Reset step failed: step=DownloadManager kind=wipe error=StateError',
      'Reset step failed: step=FailingDbWipe kind=wipe error=ArgumentError',
      'Pending reset not finished: reason=database_wipe_failed',
    ]);
  });
}

void main() {
  _downloadsStep();

  late AppDatabase db;
  late ControlledGate controlled;
  late List<String> requests;
  late List<String> events;

  setUp(() {
    db = testDatabase();
    controlled = ControlledGate(db);
    requests = [];
    events = [];
  });

  tearDown(() => controlled.dispose());

  http.Client transport() => MockClient((req) async {
    requests.add('${req.method} ${req.url.path}');
    if (req.url.path == '/auth/login') {
      return http.Response(
        jsonEncode({
          'token': 'tok',
          'media_token': 'med',
          'server_instance_id': 'inst-1',
          'user': {
            'id': testUserId,
            'username': 'tester',
            'is_admin': false,
            'is_master_admin': false,
          },
        }),
        200,
      );
    }
    if (req.url.path.endsWith('/app/info')) {
      return http.Response(
        '{"server":{"instance_id":"inst-1"},'
        '"auth":{"version":1,"signup_enabled":true}}',
        200,
      );
    }
    return http.Response('{"message":"Healthy"}', 200);
  });

  Future<ProviderContainer> scope({
    bool markerUnreadable = false,
    bool markerKept = false,
    List<LocalResettable>? wipe,
    ServerBindingRepository? repository,
    bool signedIn = false,
    AppDatabase? database,
  }) async {
    final t = transport();
    final prefs = await SharedPreferences.getInstance();
    return testContainer(
      db: database ?? db,
      gate: controlled.gate,
      credentials: signedIn ? testCredentials : null,
      overrides: [
        ...sessionApiOverrides(
          authenticated: testApiClient('http://s', t),
          unauthenticated: (url) => testApiClient(url, t),
        ),
        ...sessionOverrides(
          quiescables: const [],
          resettables: wipe ?? [ClearPrefsWipe(keepMarker: true)],
          onSessionChanged: () async {},
        ),
        credentialStoreTestOverride(),
        if (markerUnreadable)
          sharedPreferencesProvider.overrideWith(
            (_) async => _MarkerUnreadablePrefs(prefs),
          ),
        if (markerKept)
          sharedPreferencesProvider.overrideWith(
            (_) async => RefusingRemovePrefs(
              prefs,
              refuse: LocalResetService.resetPendingKey,
            ),
          ),
        if (repository != null)
          serverBindingRepositoryProvider.overrideWithValue(repository),
        sessionEventLogProvider.overrideWithValue(events.add),
      ],
    );
  }

  Future<bool?> marker() async => (await SharedPreferences.getInstance())
      .getBool(LocalResetService.resetPendingKey);

  void expectNoRawText() {
    for (final e in events) {
      expect(e, isNot(contains('disk I/O')));
      expect(e, isNot(contains('/Users/')));
    }
  }

  group('asking whether a reset is pending fails', () {
    setUp(
      () => SharedPreferences.setMockInitialValues({
        'serverUrl': 'http://s',
        LocalResetService.resetPendingKey: true,
      }),
    );

    test('at launch: the launch-fault screen, not a failed reset', () async {
      final c = await scope(markerUnreadable: true, signedIn: true);
      expect(await launched(c), const AuthLaunchFailed());
      expect(requests, isEmpty, reason: 'nothing is sent');
      expect(
        await ServerBindingRepository(db).current(),
        isNull,
        reason: 'nothing binds',
      );
      expect(events, ['Pending reset not checked: reason=marker_unreadable']);
      expect(
        await marker(),
        isTrue,
        reason: 'untouched: asked again next time',
      );
    });

    test(
      'at connect: refused with its own sentence; nothing sent or saved',
      () async {
        SharedPreferences.setMockInitialValues({
          LocalResetService.resetPendingKey: true,
        });
        final c = await scope(markerUnreadable: true);
        final outcome = await c
            .read(sessionServiceProvider)
            .connect('http://b');
        expect(
          outcome,
          isA<ConnectFailed>().having(
            (o) => o.message,
            'message',
            _settingsUnreadable,
          ),
        );
        expect(requests, isEmpty);
        expect(
          (await SharedPreferences.getInstance()).getString('serverUrl'),
          isNull,
        );
        expect(events, ['Pending reset not checked: reason=marker_unreadable']);
        expect(await marker(), isTrue);
      },
    );

    test(
      'at sign-in: refused with the same sentence; nothing sent or stored',
      () async {
        final c = await scope(markerUnreadable: true);
        final outcome = await c
            .read(sessionServiceProvider)
            .login('tester', 'pw-tester-1');
        expect(
          outcome,
          isA<SignInFailed>().having(
            (o) => o.message,
            'message',
            _settingsUnreadable,
          ),
        );
        expect(requests, isEmpty, reason: 'no credentials were sent');
        expect(await ServerBindingRepository(db).current(), isNull);
        expect(events, ['Pending reset not checked: reason=marker_unreadable']);
        expect(await marker(), isTrue);
      },
    );

    test(
      'once the marker can be read, the pending reset is finished',
      () async {
        final first = await scope(markerUnreadable: true);
        await first.read(sessionServiceProvider).connect('http://b');
        final next = await scope();
        final start = await next
            .read(sessionServiceProvider)
            .resumeSavedSession();
        expect(start.kind, SessionStartKind.resetFinished);
        expect(await marker(), isNull);
      },
    );
  });

  group('finishing a pending reset fails', () {
    setUp(
      () => SharedPreferences.setMockInitialValues({
        'serverUrl': 'http://s',
        LocalResetService.resetPendingKey: true,
      }),
    );

    Future<ProviderContainer> failing(String reason) async {
      switch (reason) {
        case 'fence_failed':
          return scope(
            repository: FailingFenceRepository(db, error: StateError(_raw)),
          );
        case 'database_wipe_failed':
          return scope(
            wipe: [
              ClearPrefsWipe(keepMarker: true),
              FailingDbWipe(StateError(_raw)),
            ],
          );
        case 'marker_not_cleared':
          return scope(markerKept: true);
        default:
          return scope(
            wipe: [
              ClearPrefsWipe(keepMarker: true),
              RecordingWipe(
                'failing',
                <String>[],
                onReset: () async => throw StateError(_raw),
              ),
            ],
          );
      }
    }

    for (final reason in _failedSteps.keys) {
      test('$reason, at launch: the sentence without the error; the marker '
          'kept; nothing binds', () async {
        final c = await failing(reason);
        final start = await c.read(sessionServiceProvider).resumeSavedSession();
        expect(start.kind, SessionStartKind.serverAddress);
        expect(start.error, _notFinished);
        expect(events, _linesOf(reason));
        expectNoRawText();
        expect(await marker(), isTrue, reason: 'the next launch tries again');
        expect(requests, isEmpty);
        expect(await ServerBindingRepository(db).current(), isNull);
      });
    }

    test('at connect: the same sentence; nothing sent', () async {
      final c = await failing('wipe_failed');
      final outcome = await c.read(sessionServiceProvider).connect('http://b');
      expect(
        outcome,
        isA<ConnectFailed>().having((o) => o.message, 'message', _notFinished),
      );
      expect(requests, isEmpty);
      expect(events, _linesOf('wipe_failed'));
      expect(await marker(), isTrue);
    });

    test('at sign-in: the same sentence; nothing sent', () async {
      final c = await failing('wipe_failed');
      final outcome = await c
          .read(sessionServiceProvider)
          .login('tester', 'pw-tester-1');
      expect(
        outcome,
        isA<SignInFailed>().having((o) => o.message, 'message', _notFinished),
      );
      expect(requests, isEmpty);
      expect(events, _linesOf('wipe_failed'));
      expectNoRawText();
      expect(await marker(), isTrue);
    });

    // A database of another version that the fence cannot get
    // past is named as such, not as a failed fence.
    test('a refused database, at launch: logged as version_refused', () async {
      final refused = _RefusedFileKept();
      addTearDown(refused.close);
      final c = await scope(repository: _RefusedFence(db), database: refused);
      final start = await c.read(sessionServiceProvider).resumeSavedSession();
      expect(start.kind, SessionStartKind.serverAddress);
      expect(start.error, _notFinished);
      expect(events, [
        'Reset step failed: ${_failedSteps['fence_failed']}',
        'Pending reset not finished: reason=version_refused',
      ]);
      expect(await marker(), isTrue, reason: 'the next launch tries again');
      expect(requests, isEmpty);
    });

    test('the next launch whose wipe succeeds finishes it', () async {
      final first = await failing('wipe_failed');
      await first.read(sessionServiceProvider).resumeSavedSession();
      final next = await scope();
      final start = await next
          .read(sessionServiceProvider)
          .resumeSavedSession();
      expect(start.kind, SessionStartKind.resetFinished);
      expect(await marker(), isNull);
    });
  });

  test('nothing pending: nothing finished, nothing logged', () async {
    SharedPreferences.setMockInitialValues({});
    final c = await scope();
    expect(
      await c.read(sessionServiceProvider).connect('http://b'),
      isA<ConnectSucceeded>(),
    );
    expect(events, isEmpty);
  });
}
