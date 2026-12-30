// The one request that edits a whole album or artist.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';

import '../helpers/answer_keys.dart';
import '../helpers/server_binding.dart' show testInstanceId;

void main() {
  _batchEditTests();
  _renameTests();
  _backgroundTests();
  _refusedStatusTests();
  _slowStatusTests();
}

TracksApi _tracksApi(String url, Client client) =>
    TracksApi(api: testApiClient(url, client));

BatchEdit _batch(CollectionScope target) => BatchFieldsEdit(
  batchId: 'batch-1',
  target: target,
  tracks: const [
    BatchEditTrack(uuidId: 'uuid-2', baseRevision: 7),
    BatchEditTrack(uuidId: 'uuid-1', baseRevision: null),
  ],
  values: const {'album': 'New', 'year': null},
  writeMode: EditWriteMode.dbAndMaster,
);

const _result = {
  'batch_id': 'batch-1',
  'changed_count': 2,
  'renamed_albums': <Object?>[],
  'tracks': [
    {'uuid_id': 'uuid-1', 'revision': 8, 'master_written': true},
    {'uuid_id': 'uuid-2', 'revision': 9, 'master_written': false},
  ],
};

Response _batchAnswer() => Response(jsonEncode(_result), 200);

/// What the app makes of [_result].
BatchEditSaved _saved({int? filesLeft}) => BatchEditSaved(
  revisions: const {'uuid-1': 8, 'uuid-2': 9},
  unwritten: const {'uuid-2'},
  filesLeft: filesLeft,
);

Map<String, Object?> _status(
  String status, {
  required int prepared,
  int? filesPending,
  Object? result,
}) => {
  'batch_id': 'batch-1',
  'status': status,
  'track_count': 400,
  'tracks_prepared': prepared,
  'files_pending': filesPending,
  'result': result,
};

void _backgroundTests() {
  const target = ArtistScope(artistId: 4);

  test('a batch the server takes for the background is not saved yet, and an '
      'answer without its id is none', () async {
    var answer = Response(jsonEncode({'batch_id': 'batch-1'}), 202);
    final api = _tracksApi(
      'http://localhost:8000',
      MockClient((_) async => answer),
    );
    expect(await api.batchEdit(_batch(target)), const BatchEditRunning());
    answer = Response('{}', 200);
    await expectLater(api.batchEdit(_batch(target)), throwsA(anything));
  });

  for (final (status, answer) in [
    (_status('waiting', prepared: 0), const BatchEditRunning(progress: 0)),
    (_status('running', prepared: 100), const BatchEditRunning(progress: 0.25)),
    (
      _status('saved', prepared: 400, filesPending: 3, result: _result),
      _saved(filesLeft: 3),
    ),
  ]) {
    test('a batch asked about by its id is ${status['status']}', () async {
      final requests = <String>[];
      final api = _tracksApi(
        'http://localhost:8000',
        MockClient((req) async {
          requests.add('${req.method} ${req.url.path}');
          return Response(jsonEncode(status), 200);
        }),
      );
      expectAnswerKeys('BatchEditStatus', status);
      expect(await api.batchEditStatus('batch-1'), answer);
      expect(requests, ['GET /tracks/batch-edit/batch-1']);
    });
  }
}

void _refusedStatusTests() {
  test('a batch refused in the background is told with the error its request '
      'would have thrown', () async {
    final api = _tracksApi(
      'http://localhost:8000',
      MockClient(
        (_) async => Response(
          jsonEncode({
            'batch_id': 'batch-1',
            'status': 'refused',
            'status_code': 507,
            'detail': {'error': 'insufficient_storage', 'message': 'Full.'},
          }),
          200,
          headers: {'x-server-instance-id': testInstanceId},
        ),
      ),
    );

    final status = await api.batchEditStatus('batch-1');

    final error = (status as BatchEditRefused).error;
    expect(
      (error.statusCode, error.errorCode, error.serverSentence, error.servedBy),
      (507, 'insufficient_storage', 'Full.', testInstanceId),
    );
  });
}

void _slowStatusTests() {
  // Virtual time: the request's limit is a Dart timer.
  testWidgets('the question where a batch stands waits two minutes for the '
      'answer, gives up in the end after one attempt, and does not report the '
      'app offline', (tester) async {
    var calls = 0;
    var offline = 0;
    var answer = Completer<Response>();
    final client = testApiClient(
      'http://localhost:8000',
      MockClient((_) {
        calls++;
        return answer.future;
      }),
    )..addNetworkFailureListener(() => offline++);
    final api = TracksApi(api: client);

    final slow = expectLater(
      api.batchEditStatus('batch-1'),
      completion(_saved(filesLeft: 3)),
    );
    await tester.pump(const Duration(minutes: 2));
    final status = _status(
      'saved',
      prepared: 400,
      filesPending: 3,
      result: _result,
    );
    answer.complete(Response(jsonEncode(status), 200));
    await slow;

    answer = Completer();
    final lost = expectLater(
      api.batchEditStatus('batch-1'),
      throwsA(isA<NetworkException>()),
    );
    await tester.pump(const Duration(hours: 1));
    await lost;
    expect(calls, 2);
    expect(offline, 0);
  });
}

void _renameTests() {
  for (final mergeWith in [null, const ArtistScope(artistId: 9)]) {
    test('sends the new name of an artist and the merge the person agreed '
        'to: ${mergeWith?.artistId}', () async {
      final bodies = <Object?>[];
      final api = _tracksApi(
        'http://localhost:8000',
        MockClient((req) async {
          bodies.add(jsonDecode(req.body));
          return _batchAnswer();
        }),
      );

      await api.batchEdit(
        ArtistRename(
          batchId: 'batch-1',
          target: const ArtistScope(artistId: 4),
          newName: 'Nonet',
          mergeWith: mergeWith,
          tracks: const [BatchEditTrack(uuidId: 'uuid-2', baseRevision: 7)],
          writeMode: EditWriteMode.dbOnly,
        ),
      );

      expect(bodies.single, {
        'batch_id': 'batch-1',
        'artist_id': 4,
        'new_artist_name': 'Nonet',
        'expected_merge_artist_id': mergeWith?.artistId,
        'tracks': [
          {'uuid_id': 'uuid-2', 'base_revision': 7},
        ],
        'write_mode': 'db_only',
      });
    });
  }
}

void _batchEditTests() {
  group('TracksApi.batchEdit', () {
    for (final (name, target, id) in [
      ('album', const AlbumScope(artistId: 4, albumId: 3), {'album_id': 3}),
      ('artist', const ArtistScope(artistId: 4), {'artist_id': 4}),
    ]) {
      test('sends the $name, each track with its base revision and the values, '
          'a cleared one too, and reads the new revisions', () async {
        final requests = <Request>[];
        final api = _tracksApi(
          'http://localhost:8000',
          MockClient((req) async {
            requests.add(req);
            return _batchAnswer();
          }),
        );

        final answer = await api.batchEdit(_batch(target));

        expectAnswerKeys('BatchEditResponse', _result);
        expect(answer, _saved());
        final req = requests.single;
        expect('${req.method} ${req.url.path}', 'POST /tracks/batch-edit');
        expect(jsonDecode(req.body), {
          'batch_id': 'batch-1',
          ...id,
          'tracks': [
            {'uuid_id': 'uuid-2', 'base_revision': 7},
            {'uuid_id': 'uuid-1', 'base_revision': null},
          ],
          'album': 'New',
          'year': null,
          'write_mode': 'db_and_master',
        });
      });
    }

    // Virtual time: the request's limit is a Dart timer.
    testWidgets('waits two minutes for an answer, gives up in the end after '
        'one attempt, and does not report the app offline', (tester) async {
      var calls = 0;
      var offline = 0;
      Completer<Response> answer = Completer();
      final client = testApiClient(
        'http://localhost:8000',
        MockClient((req) {
          calls++;
          return answer.future;
        }),
      )..addNetworkFailureListener(() => offline++);
      final api = TracksApi(api: client);
      const target = ArtistScope(artistId: 4);

      final slow = api.batchEdit(_batch(target));
      await tester.pump(const Duration(minutes: 2));
      answer.complete(_batchAnswer());
      expect(await slow, _saved());

      answer = Completer();
      final lost = expectLater(
        api.batchEdit(_batch(target)),
        throwsA(isA<NetworkException>()),
      );
      await tester.pump(const Duration(hours: 1));
      await lost;
      expect(calls, 2);
      expect(offline, 0);
    });

    test('a busy server is not asked again by itself', () async {
      var calls = 0;
      final api = _tracksApi(
        'http://localhost:8000',
        MockClient((req) async {
          calls++;
          return Response('{"detail":{"error":"server_busy"}}', 503);
        }),
      );
      await expectLater(
        api.batchEdit(_batch(const ArtistScope(artistId: 4))),
        throwsA(isA<ApiException>()),
      );
      expect(calls, 1);
    });
  });
}
