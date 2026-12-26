// A rename that asks whether to merge two artists, and a sync after which
// there is nothing left to ask.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/test_database.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _goneTests();
  _mergedElsewhereTests();
  _anotherArtistTests();
  _notDoneTests();
  _partlyElsewhereTests();
}

SeedTrack _trackOf(int id, String name, String uuid) =>
    placedTrack(uuid, (id, name), (50 + id, 'Album of $id'));

/// The app whose rename of The Band to Nonet asks, with a later rename of
/// another artist behind it.
Future<({EditOutboxHarness h, EditServer server, String id, String later})>
_asking({EditWriteMode writeMode = EditWriteMode.dbOnly}) async {
  final server = EditServer()..add(_trackOf(5, 'Trio', 'v'));
  final h = await EditOutboxHarness.onServer(testDatabase(), server);
  await h.sync();
  h.offline = true;
  final id = await h.rename(theBand, 'Nonet', writeMode: writeMode);
  final later = await h.rename(const ArtistScope(artistId: 5), 'Duo');
  server.add(_trackOf(3, 'Nonet', 'x'));
  h.offline = false;
  await h.sync();
  await h.outbox.flush();
  expect((await h.batchEntry(id)).askedMergeArtistId, 3);
  expect(server.saved, isEmpty);
  return (h: h, server: server, id: id, later: later);
}

Future<void> _syncAndSend(EditOutboxHarness h) async {
  await h.sync();
  await h.outbox.sendBatches();
}

void _goneTests() {
  for (final isDeleted in [true, false]) {
    test('a merge question closes and the renames are sent once the other '
        'artist is ${isDeleted ? 'deleted' : 'renamed'}', () async {
      final (:h, :server, :id, :later) = await _asking();
      server.convert('v');
      await _syncAndSend(h);
      expect((await h.batchEntry(id)).askedMergeArtistId, 3);

      isDeleted
          ? server.delete('x')
          : server.change('x', {'artist': 'Octet', 'album_artist': 'Octet'});
      await _syncAndSend(h);
      expect(server.saved, [id, later]);
      expect(server.merges, isEmpty);
      expect(await h.entries(), isEmpty);
    });
  }
}

void _mergedElsewhereTests() {
  test('a rename whose merge another device made ends without a question or a '
      'refusal', () async {
    final (:h, :server, :id, :later) = await _asking();
    for (final uuid in ['a', 'b', 'c', 's']) {
      server.change(uuid, {'artist': 'Nonet', 'album_artist': 'Nonet'});
    }

    await _syncAndSend(h);
    expect(server.saved, [later]);
    expect(await h.entries(), isEmpty);
  });
}

void _anotherArtistTests() {
  test('a merge question about an artist who was renamed asks about the one '
      'who has the name now', () async {
    final (:h, :server, :id, :later) = await _asking();
    server
      ..change('x', {'artist': 'Octet', 'album_artist': 'Octet'})
      ..add(_trackOf(4, 'Nonet', 'n'));

    await _syncAndSend(h);
    final entry = await h.batchEntry(id);
    expect(
      (entry.status, entry.askedMergeArtistId),
      (PendingEditStatus.conflicted, 4),
    );
    expect(server.saved, isEmpty);
  });
}

void _notDoneTests() {
  for (final (title, name, writeMode) in const [
    ('to another name', 'Octet', EditWriteMode.dbOnly),
    (
      'to the new name, while the files are to be written,',
      'Nonet',
      EditWriteMode.dbAndMaster,
    ),
  ]) {
    test('a rename whose tracks another device moved $title is rejected and '
        'not taken as done', () async {
      final (:h, :server, :id, :later) = await _asking(writeMode: writeMode);
      for (final uuid in ['a', 'b', 'c', 's']) {
        server.change(uuid, {'artist': name, 'album_artist': name});
      }

      await _syncAndSend(h);
      expect((await h.batchEntry(id)).status, PendingEditStatus.rejected);
      expect(server.saved, [later]);
    });
  }
}

void _partlyElsewhereTests() {
  test('a rename whose tracks another device moved by their album artist alone '
      'is rejected and the app shows the artist they still have', () async {
    final (:h, :server, :id, later: _) = await _asking();
    for (final uuid in ['a', 'b', 'c', 's']) {
      server.change(uuid, {'album_artist': 'Nonet'});
    }

    await _syncAndSend(h);
    await h.sync();
    expect((await h.batchEntry(id)).status, PendingEditStatus.rejected);
    expect(await h.shownOnAll('artist'), containsPair('a', 'The Band'));
  });

  test('a rename that another device finished in its own spelling leaves that '
      'spelling shown', () async {
    final (:h, :server, id: _, later: _) = await _asking();
    for (final uuid in ['a', 'b', 'c', 's']) {
      server.change(uuid, {'artist': 'NONET', 'album_artist': 'NONET'});
    }

    await _syncAndSend(h);
    await h.sync();
    expect(await h.shownOnAll('artist'), containsPair('a', 'NONET'));
  });
}
