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

void main() => _batchEditTests();

TracksApi _tracksApi(String url, Client client) =>
    TracksApi(api: testApiClient(url, client));

BatchEdit _batch(CollectionScope target) => BatchEdit(
  batchId: 'batch-1',
  target: target,
  tracks: const [
    BatchEditTrack(uuidId: 'uuid-2', baseRevision: 7),
    BatchEditTrack(uuidId: 'uuid-1', baseRevision: null),
  ],
  values: const {'album': 'New', 'year': null},
  writeMode: EditWriteMode.dbAndMaster,
);

Response _batchAnswer() => Response(
  jsonEncode({
    'batch_id': 'batch-1',
    'tracks': [
      {'uuid_id': 'uuid-1', 'revision': 8, 'master_written': true},
      {'uuid_id': 'uuid-2', 'revision': 9, 'master_written': false},
    ],
  }),
  200,
);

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

        final revisions = await api.batchEdit(_batch(target));

        expect(revisions, {'uuid-1': 8, 'uuid-2': 9});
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
      expect(await slow, hasLength(2));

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
