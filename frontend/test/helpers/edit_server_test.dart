// The answers that EditServer gives about a batch, beside the keys that the
// server lists for its own.
import 'package:flutter_test/flutter_test.dart';

import 'answer_keys.dart';
import 'edit_server.dart';
import 'library_seed.dart';

const _album = <String, dynamic>{
  'batch_id': 'batch-1',
  'album_id': 3,
  'album': 'Sunrise',
  'tracks': [
    {'uuid_id': 'a', 'base_revision': 1},
    {'uuid_id': 'b', 'base_revision': 1},
  ],
  'write_mode': 'db_only',
};

typedef _Json = Map<String, dynamic>;

List<_Json> _listIn(_Json json, String field) =>
    (json[field] as List).cast<_Json>();

/// What [server] answers to the batch [body].
Future<(int, _Json)> _send(EditServer server, _Json body) async {
  final (status, answer) = await server.http.onBatchEdit(body);
  return (status, answer! as _Json);
}

Future<_Json> _statusOf(EditServer server, String batchId) async {
  final (_, answer) = await server.http.onBatchEditStatus(batchId);
  return answer! as _Json;
}

void main() {
  _savedTests();
  _backgroundTests();
  _conflictTests();
  _refusedMergeTests();
}

void _savedTests() {
  test('a saved batch is answered with the keys the server lists, the number '
      'of its tracks and the albums with another name', () async {
    final server = EditServer();
    final (status, saved) = await _send(server, _album);

    expect(status, 200);
    expectAnswerKeys('BatchEditResponse', saved);
    expectAnswerKeys('BatchEditedTrack', _listIn(saved, 'tracks').first);
    expect(saved['changed_count'], 2);
    final [renamed] = _listIn(saved, 'renamed_albums');
    expectAnswerKeys('RenamedAlbum', renamed);
    expect(renamed, {
      'album_id': 3,
      'old_name': 'Morning',
      'new_name': 'Sunrise',
    });

    final (_, regrouped) = await _send(server, {
      'batch_id': 'batch-2',
      'artist_id': 7,
      'genre': 'Jazz',
      'tracks': [
        for (final track in server.tracks.values)
          {'uuid_id': track.seed.uuid, 'base_revision': track.revision},
      ],
      'write_mode': 'db_only',
    });
    expect(regrouped['changed_count'], 4);
    expect(regrouped['renamed_albums'], isEmpty);
  });
}

void _backgroundTests() {
  test('a batch in the background is accepted, runs, and is saved or refused '
      'with the keys the server lists', () async {
    final server = EditServer();
    final running = server.acceptOnce();
    final (status, accepted) = await _send(server, _album);
    expect(status, 202);
    expectAnswerKeys('BatchEditAccepted', accepted);

    running.prepare(1, of: 2);
    expectAnswerKeys('BatchEditStatus', await _statusOf(server, 'batch-1'));

    running.save();
    final saved = await _statusOf(server, 'batch-1');
    expectAnswerKeys('BatchEditStatus', saved);
    expectAnswerKeys('BatchEditResponse', saved['result'] as _Json);

    final refused = server.acceptOnce();
    await _send(server, {..._album, 'batch_id': 'batch-2'});
    refused.refuse(nameInUse);
    expectAnswerKeys('BatchEditRefused', await _statusOf(server, 'batch-2'));
  });
}

void _conflictTests() {
  test('a batch in conflict is answered with the keys the server lists, also '
      'for each track', () async {
    final server = EditServer()..change('a', {'genre': 'Theirs'});
    final (status, answer) = await _send(server, _album);

    expect(status, 409);
    final detail = answer['detail'] as _Json;
    expectAnswerKeys('batch_revision_conflict', detail);
    final [track] = _listIn(detail, 'conflicts');
    expectAnswerKeys('batch_revision_conflict_track', track);
  });
}

void _refusedMergeTests() {
  test('a rename to the name of another artist is refused with the keys the '
      'server lists', () async {
    final server = EditServer()
      ..add(
        const SeedTrack(
          uuid: 'n',
          title: 'Night',
          artistId: 4,
          artist: 'Nonet',
          albumId: 12,
          album: 'Stars',
        ),
      );
    final (status, answer) = await _send(server, {
      'batch_id': 'batch-1',
      'artist_id': 7,
      'new_artist_name': 'Nonet',
      'expected_merge_artist_id': null,
      'tracks': [
        for (final track in server.tracks.values)
          if (track.artistId == 7)
            {'uuid_id': track.seed.uuid, 'base_revision': track.revision},
      ],
      'write_mode': 'db_only',
    });

    expect(status, 409);
    expectAnswerKeys('unexpected_artist_merge', answer['detail'] as _Json);
  });
}
