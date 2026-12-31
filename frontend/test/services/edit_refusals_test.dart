// What each refusal of the server does with a queued edit, of one track and of
// a whole album.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _sameStateTests();
  _goneTests();
  _editableFieldsTests();
  _unreadableTests();
}

typedef _State = (String status, String? reason);

/// What becomes of an edit of track 'c' and of a batch with 'b' and 'a', each
/// answered with [answer].
Future<({_State track, _State batch})> _refuseBoth(
  AppDatabase db,
  ServerAnswer answer,
) async {
  final server = EditServer();
  final h = await EditOutboxHarness.onServer(db, server);
  server.http.onPatchTrack = (_, _) => answer;
  await h.editTrack('c', {'genre': 'Folk'});
  final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
  server.answerOnce(answer);
  await h.outbox.flush();
  _State stateOf(PendingEdit entry) => (entry.status, entry.rejectionReason);
  final track = (await h.entries()).singleWhere((e) => e.uuidId == 'c');
  return (track: stateOf(track), batch: stateOf(await h.batchEntry(id)));
}

const _invalidYear = {
  'detail': [
    {
      'loc': ['body', 'year'],
      'msg': 'Input should be a valid integer',
    },
  ],
};

/// Newer versions, told both as for one track and as for a batch.
const _newerVersions = {
  'detail': {
    'error': 'revision_conflict',
    'current_revision': 4,
    'conflicts': [
      {'uuid_id': 'a', 'current_revision': 4},
    ],
  },
};

final List<(String, ServerAnswer, _State)> _refusals = [
  (
    'a full disk',
    diskFull,
    ('pending', 'Not enough space. Nothing was changed.'),
  ),
  (
    'a file the server may not read',
    refusal(500, 'track_file_unreadable', 'No access.', retryable: false),
    ('pending', 'No access.'),
  ),
  (
    'a final refusal of another kind',
    refusal(403, 'edits_disabled', 'Edits are off.', retryable: false),
    ('pending', 'Edits are off.'),
  ),
  (
    'an ended sign-in',
    refusal(
      401,
      'invalid_token',
      'The session token is not valid.',
      retryable: false,
    ),
    ('pending', null),
  ),
  (
    'a conflict that is not about versions',
    refusal(409, 'library_locked', 'A repair runs.', retryable: false),
    ('pending', 'A repair runs.'),
  ),
  ('a track being deleted', trackPendingDeletion, ('pending', null)),
  ('newer versions', (409, _newerVersions), ('conflicted', null)),
  ('a name in use', nameInUse, ('rejected', 'The name is taken.')),
  (
    'an id that has another request',
    operationConflict,
    ('rejected', 'The server did not accept this edit. Make it again.'),
  ),
  (
    'an edit that is too large',
    (413, {'detail': 'Request body too large'}),
    ('rejected', 'The server did not accept this edit. It was too large.'),
  ),
  (
    'a value that is not valid',
    (422, _invalidYear),
    (
      'rejected',
      'The server did not accept this edit. One of its values is not valid.',
    ),
  ),
];

void _sameStateTests() {
  test('the same refusal gives the edit of one track and a batch the same '
      'state', () async {
    for (final (name, answer, expected) in _refusals) {
      final states = await _refuseBoth(testDatabase(), answer);
      expect(states, (track: expected, batch: expected), reason: name);
    }
  });
}

void _goneTests() {
  test('an edit of a track and one of an album that the server no longer has '
      'are rejected, each in its own words', () async {
    for (final status in [404, 410]) {
      final states = await _refuseBoth(testDatabase(), (
        status,
        {'detail': 'gone'},
      ));
      expect(states, (
        track: ('rejected', trackGoneRejectionReason),
        batch: ('rejected', collectionGoneRejectionReason(firstAlbum)),
      ), reason: '$status');
    }
  });
}

void _editableFieldsTests() {
  test('a value that is not valid makes the app ask again what may be edited, '
      'for one track and for a batch', () async {
    final edits = <String, Future<void> Function(EditOutboxHarness h)>{
      'track': (h) => h.editTrack('c', {'genre': 'Folk'}),
      'batch': (h) => h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'}),
    };
    for (final MapEntry(key: name, value: edit) in edits.entries) {
      var asked = 0;
      final server = EditServer()..answerOnce((422, _invalidYear));
      server.http.onPatchTrack = (_, _) => (422, _invalidYear);
      final h = await EditOutboxHarness.onServer(
        testDatabase(),
        server,
        overrides: [
          appInfoProvider.overrideWith((ref) async {
            asked++;
            return defaultAppInfo();
          }),
        ],
      );
      await readTestProvider(h.container, appInfoProvider);
      await edit(h);
      await h.outbox.flush();
      await h.container.pump();
      expect(asked, 2, reason: name);
      expect(
        (await h.entries()).single.rejectionReason,
        'The server did not accept this edit. One of its values is not valid.',
      );
    }
  });
}

void _unreadableTests() {
  test('a batch whose conflict names no revision stays as it was sent, and '
      'the next batch is saved', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    await h.editAll(otherAlbum, ['c'], {'genre': 'Folk'});
    server.answerOnce((
      409,
      {
        'detail': {
          'error': 'revision_conflict',
          'conflicts': [
            {'uuid_id': 'a'},
          ],
        },
      },
    ));
    await h.outbox.flush();
    expect((await h.batchEntry(id)).status, 'pending');
    expect(server.valuesOf('genre'), {
      'b': null,
      'a': null,
      'c': 'Folk',
      's': null,
    });

    await h.outbox.flush();
    expect(server.valuesOf('genre')['a'], 'Jazz');
    expect(await h.entries(), isEmpty);
  });
}
