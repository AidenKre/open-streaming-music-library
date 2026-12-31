import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/history_sync_service.dart';
import 'package:frontend/services/library_sync_status.dart';

import '../helpers/library_sync_container.dart';
import '../helpers/test_container.dart';

const _noFolder = "This account's music folder on the server is not usable.";
const _noPermission = "The server doesn't have permission to read this music.";

const _syncing = TrackSyncState(isSyncing: true, library: SyncingLine());
const _failed = TrackSyncState(error: 'boom', library: SyncFailedLine());
const _restored = TrackSyncState(
  error: 'regressed',
  library: ServerRestoredLine(),
);

TrackSyncState _refused(String sentence) =>
    TrackSyncState(error: 'refused', library: SyncRefusedLine(sentence));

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
  _listensTests();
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
        final (c, _, _) = await librarySyncContainer(state);
        expect(c.read(syncLineProvider), says);
      });
    }

    test('follows each new outcome and keeps no older sentence', () async {
      final unanswered = testContainer(offline: false);
      expect(unanswered.read(syncLineProvider), _saysNothing);
      final (c, sync, _) = await librarySyncContainer(_refused(_noFolder));
      expect(c.read(syncLineProvider), _saysRefused(_noFolder));
      sync.set(_refused(_noPermission));
      expect(c.read(syncLineProvider), _saysRefused(_noPermission));
      sync.set(_syncing);
      expect(c.read(syncLineProvider), _saysSyncing);
      sync.set(_failed);
      expect(c.read(syncLineProvider), _saysFailed);
      sync.set(_restored);
      expect(c.read(syncLineProvider), _saysRestored);
      sync.set(const TrackSyncState());
      expect(c.read(syncLineProvider), _saysNothing);
      // A refresh of one track is no sync of the library.
      sync.set(const TrackSyncState(isSyncing: true));
      expect(c.read(syncLineProvider), _saysNothing);
      sync.set(const TrackSyncState(error: 'refresh failed'));
      expect(c.read(syncLineProvider), _saysNothing);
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
        final (c, _, offline) = await librarySyncContainer(state);
        expect(c.read(syncLineProvider), says);
        offline.set(true);
        expect(c.read(syncLineProvider), _saysNothing);
        offline.set(false);
        expect(c.read(syncLineProvider), says);
      });
    }

    test('a failure that came while offline is said', () async {
      final (c, sync, offline) = await librarySyncContainer(
        _syncing,
        offline: true,
      );
      expect(c.read(syncLineProvider), _saysNothing);
      sync.set(_failed);
      expect(c.read(syncLineProvider), _saysNothing);
      offline.set(false);
      expect(c.read(syncLineProvider), _saysFailed);
    });
  });
}

void _listensTests() {
  test('listens restored from a backup are said while the library has nothing '
      'to say, and never offline', () async {
    final (c, sync, offline) = await librarySyncContainer(
      const TrackSyncState(),
    );
    final history = c.read(historySyncStatusProvider);
    final saysListensRestored = _line<ListensRestoredLine>(
      "The server's listening history looks restored from an older backup. "
      "This device can't load new listens from it until it is reset.",
    );
    expect(c.read(syncLineProvider), _saysNothing);

    history.value = const HistorySyncStatus(serverRegressed: true);
    expect(c.read(syncLineProvider), saysListensRestored);
    for (final (state, says) in [
      (_syncing, _saysSyncing),
      (_failed, _saysFailed),
      (_restored, _saysRestored),
    ]) {
      sync.set(state);
      expect(c.read(syncLineProvider), says);
    }
    sync.set(const TrackSyncState());
    offline.set(true);
    expect(c.read(syncLineProvider), _saysNothing);
    offline.set(false);
    expect(c.read(syncLineProvider), saysListensRestored);

    history.value = const HistorySyncStatus(lastError: 'boom');
    expect(c.read(syncLineProvider), _saysNothing);
  });
}
