import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_sync_status.dart';

import '../helpers/stub_track_sync.dart';
import '../helpers/test_container.dart';
import '../helpers/test_offline.dart';

const _noFolder = "This account's music folder on the server is not usable.";
const _noPermission = "The server doesn't have permission to read this music.";

const _syncing = TrackSyncState(isSyncing: true, librarySyncing: true);
const _failed = TrackSyncState(error: 'boom', libraryError: 'boom');
const _restored = TrackSyncState(
  error: 'regressed',
  libraryError: 'regressed',
  libraryServerRestored: true,
);

TrackSyncState _refused(String sentence) => TrackSyncState(
  error: 'refused',
  libraryError: 'refused',
  libraryRefusal: sentence,
);

final _saysNothing = _line<NoSyncLine>(null);
final _saysSyncing = _line<SyncingLine>('Syncing your library…');
final _saysFailed = _line<SyncFailedLine>("Couldn't sync your library.");
final _saysRestored = _line<ServerRestoredLine>(
  "The server's library looks restored from an older backup. This device "
  "can't sync with it until it is reset.",
);

Matcher _saysRefused(String sentence) => _line<SyncRefusedLine>(sentence);

Matcher _line<T extends SyncLine>(String? message) =>
    isA<T>().having((line) => line.message, 'message', message);

void main() {
  _statusTests();
  _offlineTests();
}

typedef _Harness = ({
  RecordingTrackSync sync,
  TestOffline offline,
  SyncLine Function() line,
});

Future<_Harness> _start(TrackSyncState initial, {bool offline = false}) async {
  final sync = RecordingTrackSync(initial: initial);
  final mode = TestOffline(offline);
  final container = testContainer(
    overrides: [
      trackSyncProvider.overrideWith(() => sync),
      offlineModeProvider.overrideWith(() => mode),
    ],
  );
  await container.read(trackSyncProvider.future);
  return (
    sync: sync,
    offline: mode,
    line: () => container.read(syncLineProvider),
  );
}

void _statusTests() {
  group('the line of a library sync', () {
    for (final (name, state, says) in [
      ('that succeeded or never ran', const TrackSyncState(), _saysNothing),
      ('that runs', _syncing, _saysSyncing),
      ('that failed', _failed, _saysFailed),
      ('the server refused', _refused(_noFolder), _saysRefused(_noFolder)),
      ('with a restored server', _restored, _saysRestored),
    ]) {
      test(name, () async {
        final h = await _start(state);
        expect(h.line(), says);
      });
    }

    test('follows each new outcome and keeps no older sentence', () async {
      final h = await _start(_refused(_noFolder));
      expect(h.line(), _saysRefused(_noFolder));
      h.sync.set(_refused(_noPermission));
      expect(h.line(), _saysRefused(_noPermission));
      h.sync.set(_syncing);
      expect(h.line(), _saysSyncing);
      h.sync.set(_failed);
      expect(h.line(), _saysFailed);
      h.sync.set(_restored);
      expect(h.line(), _saysRestored);
      h.sync.set(const TrackSyncState());
      expect(h.line(), _saysNothing);
    });
  });
}

void _offlineTests() {
  group('offline there is nothing to say, and back online', () {
    for (final (name, state, says) in [
      ('a failure', _failed, _saysFailed),
      ('a refusal', _refused(_noFolder), _saysRefused(_noFolder)),
      ('a restored server', _restored, _saysRestored),
    ]) {
      test('$name is said again', () async {
        final h = await _start(state);
        expect(h.line(), says);
        h.offline.set(true);
        expect(h.line(), _saysNothing);
        h.offline.set(false);
        expect(h.line(), says);
      });
    }

    test('a failure that came while offline is said', () async {
      final h = await _start(_syncing, offline: true);
      expect(h.line(), _saysNothing);
      h.sync.set(_failed);
      expect(h.line(), _saysNothing);
      h.offline.set(false);
      expect(h.line(), _saysFailed);
    });
  });
}
