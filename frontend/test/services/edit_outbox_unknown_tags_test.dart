// An edit where this app does not know that no tag changed since the version it
// was made on: it asks the person, and writes nothing over what they never saw.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/test_database.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _leftBatchTests();
  _hiddenChangeTests();
}

Future<EditOutboxHarness> _offlineApp(EditServer server) async {
  final h = await EditOutboxHarness.onServer(testDatabase(), server);
  await h.sync();
  h.offline = true;
  return h;
}

Future<void> _send(EditOutboxHarness h) async {
  h.offline = false;
  await h.outbox.flush();
}

Future<void> _syncAndSend(EditOutboxHarness h) async {
  h.offline = false;
  await h.sync();
  await h.outbox.flush();
}

/// The status of each queued edit, by its track or its batch.
Future<Map<String, String>> _statuses(EditOutboxHarness h) async => {
  for (final entry in await h.entries())
    entry.uuidId ?? entry.batchId!: entry.status,
};

/// A track that another device moved out of the album of a waiting edit, with
/// the edited tag changed there too.
void _leftBatchTests() {
  test('a track that leaves an album edit still asks about the tag that '
      'another device changed', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server.change('a', {'genre': 'Pop', 'album': 'Evening'});

    await _syncAndSend(h);
    expect(server.valuesOf('genre')['a'], 'Pop');
    expect(await _statuses(h), {'a': PendingEditStatus.conflicted});
  });
}

/// A later edit of a track whose tag another device changed, where an earlier
/// waiting edit writes the same field and so hides that change.
void _hiddenChangeTests() {
  test('a later edit asks about a changed tag when its track leaves the rename '
      'before it', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.rename(theBand, 'Octet');
    await h.editTrack('a', {'artist': 'Solo'});
    server.change('a', {'artist': 'Guest', 'album_artist': 'Guest'});

    await _syncAndSend(h);
    expect(server.valuesOf('artist')['a'], 'Guest');
    expect(await _statuses(h), {'a': PendingEditStatus.conflicted});
  });

  test('a later edit asks about a changed tag when the rename before it is '
      'refused before any version check', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.rename(theBand, 'Octet');
    await h.editTrack('a', {'artist': 'Solo'});
    server
      ..change('a', {'artist': 'Guest'})
      ..answerOnce(operationConflict);

    await _syncAndSend(h);
    expect(server.valuesOf('artist')['a'], 'Guest');
    expect((await h.entries()).last.status, PendingEditStatus.conflicted);
  });

  test('a later edit asks about a changed tag when "Take server" drops its '
      'track from the rename before it', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    final rename = await h.rename(theBand, 'Octet');
    await h.editTrack('a', {'artist': 'Solo'});
    server.change('b', {'genre': 'Pop'});
    await _send(h);
    server.change('a', {'artist': 'Guest'});
    await h.sync();

    await h.outbox.resolveTakeServer((await h.batchEntry(rename)).id);
    await h.outbox.flush();
    expect(server.valuesOf('artist')['a'], 'Guest');
    expect(await _statuses(h), {'a': PendingEditStatus.conflicted});
  });
}
