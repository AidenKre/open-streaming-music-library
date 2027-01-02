// How the last library sync ended is one value, which only a run of a library
// sync that ends well or fails replaces.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/library_seed.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

const _noFolder = "This account's music folder on the server is not usable.";
const _noAccess = "This account can't read the server's music.";

http.Response _json(int status, Object body, {String? server}) => http.Response(
  jsonEncode(body),
  status,
  headers: {
    'content-type': 'application/json',
    'x-server-instance-id': ?server,
  },
);

/// The changes up to [latest], the newest of which the page holds.
http.Response _changes(int latest, {String? server}) => _json(200, {
  'changes': [
    {'type': 'delete', 'revision': latest, 'uuid_id': 'gone'},
  ],
  'latestRevision': latest,
}, server: server);

http.Response _track() => _json(
  200,
  seedTrackJson(
    const SeedTrack(uuid: 't', title: 'T', artistId: 1, artist: 'A'),
  ),
);

http.Response _refused(
  String? sentence, {
  String? msg,
  bool? isRetryable = false,
}) => _json(503, {
  'detail': {
    'error': 'library_folder_unusable',
    'message': ?sentence,
    'msg': ?msg,
    'retryable': ?isRetryable,
  },
});

/// The library of a signed-in device and the server, whose next answers a
/// test sets.
class _Library {
  _Library._(this._answer);

  static Future<_Library> create() async {
    SharedPreferences.setMockInitialValues({});
    final db = testDatabase();
    await seedTestBinding(db, baseUrl: 'http://s');
    final gate = ControlledGate(db);
    addTearDown(gate.dispose);
    final library = _Library._(() => _changes(5));
    final api = testApiClient(
      'http://s',
      MockClient((_) async {
        await library.hold;
        return library._answer();
      }),
    );
    library.container = testContainer(
      db: db,
      api: api,
      gate: gate.gate,
      offline: false,
      overrides: [tracksApiProvider.overrideWithValue(TracksApi(api: api))],
    );
    await library.container.read(trackSyncProvider.future);
    await verifyGate(gate, url: 'http://s', instanceId: 'inst-1');
    await gate.gate.awaitVerified();
    return library;
  }

  late final ProviderContainer container;
  http.Response Function() _answer;

  /// What each answer waits for.
  Future<void>? hold;

  TrackSyncNotifier get sync => container.read(trackSyncProvider.notifier);

  SyncLine get end => container.read(trackSyncProvider).value!.library;

  Future<void> syncAnswered(http.Response answer) {
    _answer = () => answer;
    return sync.sync();
  }

  Future<bool> refreshAnswered(http.Response answer) {
    _answer = () => answer;
    return sync.refreshTrack('t');
  }
}

void main() {
  _sequenceTests();
  _runningTests();
  _otherServerTests();
}

void _sequenceTests() {
  test('each library sync leaves its own end, and a refresh of one track or '
      'an answer that the person is signed out leaves the last one', () async {
    final library = await _Library.create();
    expect(library.end, const NoSyncLine());
    const folder = SyncRefusedLine(_noFolder);
    final broken = http.Response('server error', 500);
    final signedOut = _json(401, {
      'detail': {'code': 'invalid_token'},
    });
    final steps = <(String, Future<void> Function(), SyncLine)>[
      ('good', () => library.syncAnswered(_changes(5)), const NoSyncLine()),
      ('refused', () => library.syncAnswered(_refused(_noFolder)), folder),
      ('refresh fails', () => library.refreshAnswered(broken), folder),
      (
        'refresh refused',
        () => library.refreshAnswered(_refused(_noAccess)),
        folder,
      ),
      (
        'good refresh after a refusal',
        () async => expect(await library.refreshAnswered(_track()), isTrue),
        folder,
      ),
      ('signed out', () => library.syncAnswered(signedOut), folder),
      (
        'refused otherwise',
        () => library.syncAnswered(_refused(_noAccess)),
        const SyncRefusedLine(_noAccess),
      ),
      (
        'refused without a sentence',
        () => library.syncAnswered(_refused(null)),
        const SyncFailedLine(),
      ),
      (
        'blank message',
        () => library.syncAnswered(_refused('   ', msg: _noAccess)),
        const SyncRefusedLine(_noAccess),
      ),
      (
        'nothing to say',
        () => library.syncAnswered(_refused('', msg: ' ')),
        const SyncFailedLine(),
      ),
      (
        'refused again',
        () => library.syncAnswered(_refused(_noFolder)),
        folder,
      ),
      (
        'good after a refusal',
        () => library.syncAnswered(_changes(5)),
        const NoSyncLine(),
      ),
      (
        'not said to be final',
        () => library.syncAnswered(_refused(_noFolder, isRetryable: null)),
        const SyncFailedLine(),
      ),
      (
        'older than this device',
        () => library.syncAnswered(_changes(2)),
        const ServerRestoredLine(),
      ),
      (
        'ordinary failure after an older server',
        () => library.syncAnswered(broken),
        const SyncFailedLine(),
      ),
      (
        'older again',
        () => library.syncAnswered(_changes(2)),
        const ServerRestoredLine(),
      ),
      (
        'refresh after it',
        () => library.refreshAnswered(broken),
        const ServerRestoredLine(),
      ),
      (
        'good again',
        () => library.syncAnswered(_changes(5)),
        const NoSyncLine(),
      ),
      (
        'refresh after a good one',
        () => library.refreshAnswered(broken),
        const NoSyncLine(),
      ),
    ];
    for (final (name, run, end) in steps) {
      await run();
      expect(library.end, end, reason: name);
      expect(library.container.read(syncLineProvider), end, reason: name);
    }
  });
}

void _runningTests() {
  test('while a library sync runs its line says so, and while one track is '
      'refreshed the last end stands', () async {
    final library = await _Library.create();
    await library.syncAnswered(_refused(_noFolder));
    for (final (run, during) in <(Future<void> Function(), SyncLine)>[
      (
        () => library.refreshAnswered(_refused(_noAccess)),
        const SyncRefusedLine(_noFolder),
      ),
      (() => library.syncAnswered(_changes(5)), const SyncingLine()),
    ]) {
      final held = Completer<void>();
      library.hold = held.future;
      final running = Completer<void>();
      final states = library.container.listen(trackSyncProvider, (_, next) {
        if (next.value!.isSyncing) running.complete();
      });
      final end = run();
      await running.future;
      expect(library.end, during);
      states.close();
      held.complete();
      await end;
    }
    expect(library.end, const NoSyncLine());
  });
}

void _otherServerTests() {
  test('an answer of another server leaves the last end', () async {
    final library = await _Library.create();
    await library.syncAnswered(_refused(_noFolder));
    await library.syncAnswered(_changes(5, server: 'inst-2'));
    expect(library.end, const SyncRefusedLine(_noFolder));
  });
}
