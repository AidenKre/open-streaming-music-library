import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/history_api.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

/// An event whose text takes four bytes a character, one of them escaped.
HistoryEventPayload _largeEvent(int i) => HistoryEventPayload(
  eventUuid: 'e-$i',
  kind: '🎵' * 64,
  entityType: '🎵' * 64,
  entityRef: '"${'🎵' * 255}',
  occurredAt: 1000,
  secondsPlayed: 30.5,
);

void main() {
  test('a full batch is sent in the bytes that were counted for it, within '
      'the limit', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db);
    final repository = HistoryRepository(db);
    for (var i = 0; i < 200; i++) {
      await repository.insertLocal(token, _largeEvent(i));
    }
    final sent = <http.Request>[];
    final api = HistoryApi(
      api: testApiClient(
        'http://srv',
        MockClient((request) async {
          sent.add(request);
          return http.Response('{"acknowledged":[]}', 200);
        }),
      ),
    );

    final batch = (await repository.nextUploadBatch(token))!;
    await api.post(batch);

    final bytes = sent.single.bodyBytes;
    expect(jsonDecode(utf8.decode(bytes)), batch.toJson());
    expect(batch.events.length, inExclusiveRange(1, 200));
    expect(bytes.length, lessThanOrEqualTo(256 * 1024));

    // The count is the sent size: that many bytes hold the same events, and
    // one byte less holds one event less.
    final exact = await repository.nextUploadBatch(
      token,
      maxBytes: bytes.length,
    );
    expect(exact!.eventUuids, batch.eventUuids);
    final short = await repository.nextUploadBatch(
      token,
      maxBytes: bytes.length - 1,
    );
    expect(short!.events.length, batch.events.length - 1);
  });
}
