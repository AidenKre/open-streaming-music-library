// The /history transport and the `history` capability.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/history_api.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/history_event.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

HistoryEventPayload _event(String uuid, {String ref = 'track-1'}) =>
    HistoryEventPayload(
      eventUuid: uuid,
      kind: 'play',
      entityType: 'track',
      entityRef: ref,
      occurredAt: 1000,
      secondsPlayed: 30.5,
      trackLength: null,
    );

/// The body of a POST with the one event `a`, written out.
const _bodyOfA =
    '{"events":[{"event_uuid":"a","kind":"play","entity_type":"track",'
    '"entity_ref":"track-1","occurred_at":1000,"seconds_played":30.5,'
    '"track_length":null}]}';

/// The body of a POST with a first event whose reference needs escapes and
/// more than one byte a character.
const _bodyOfTwo =
    r'{"events":[{"event_uuid":"a","kind":"play","entity_type":"track",'
    r'"entity_ref":"é🎵\"\\","occurred_at":1000,"seconds_played":30.5,'
    r'"track_length":null},{"event_uuid":"b","kind":"play",'
    r'"entity_type":"track","entity_ref":"track-1","occurred_at":1000,'
    r'"seconds_played":30.5,"track_length":null}]}';

/// A server that wants a wait answers a batch.
void _waitTests() {
  /// Posts one event to a server that gives [answers] in turn.
  Future<({List<String> bodies, List<Duration> waits, Object? end})> post(
    List<http.Response> answers,
  ) async {
    final bodies = <String>[];
    final waits = <Duration>[];
    final client = testApiClient(
      'http://srv',
      MockClient((req) async {
        bodies.add(req.body);
        return answers[bodies.length - 1];
      }),
    )..setDelayFnForTest((wait) async => waits.add(wait));
    final end = await HistoryApi(api: client)
        .post(HistoryUploadBatch([_event('a')]))
        .then<Object?>((ack) => ack, onError: (Object e) => e);
    return (bodies: bodies, waits: waits, end: end);
  }

  http.Response busy(String wait, {String body = 'busy'}) =>
      http.Response(body, 503, headers: {'retry-after': wait});

  test('a batch is sent again after the wait the server asks for, and not '
      'when the wait is too long or another try cannot help', () async {
    final again = await post([
      busy('2'),
      http.Response('{"acknowledged":["a"]}', 200),
    ]);
    expect(again.end, ['a']);
    expect(again.waits, [const Duration(seconds: 2)]);
    expect(again.bodies, [_bodyOfA, _bodyOfA]);

    for (final (answer, wait) in [
      (busy('11'), const Duration(seconds: 11)),
      (busy('2', body: '{"detail":{"retryable":false}}'), Duration(seconds: 2)),
    ]) {
      final ended = await post([answer]);
      expect(
        ended.end,
        isA<ApiException>()
            .having((e) => e.statusCode, 'status', 503)
            .having((e) => e.headerRetryAfter, 'wait', wait),
      );
      expect(ended.waits, isEmpty);
      expect(ended.bodies, [_bodyOfA]);
    }
  });
}

void _capabilityTests() {
  group('AppInfo history capability', () {
    test('advertised version 1 is supported', () {
      final info = AppInfo.fromJson({
        'history': {'version': 1},
      });
      expect(info.supportsHistory, isTrue);
    });

    test('a missing or malformed block means unsupported', () {
      for (final json in <Map<String, dynamic>>[
        {},
        {'history': true},
        {
          'history': {'version': 'one'},
        },
      ]) {
        final info = AppInfo.fromJson(json);
        expect(info.supportsHistory, isFalse, reason: '$json');
      }
    });

    test('the cached blob carries the block', () {
      expect(
        AppInfo.fromJson({
          'history': {'version': 1},
        }).supportsHistory,
        isTrue,
      );
      expect(AppInfo.fromJson(<String, dynamic>{}).supportsHistory, isFalse);
    });
  });
}

void main() {
  _waitTests();
  _capabilityTests();

  late List<http.Request> requests;
  late ApiClient client;

  void serve(http.Response Function(http.Request) handler) {
    requests = [];
    client = testApiClient(
      'http://srv',
      MockClient((req) async {
        requests.add(req);
        return handler(req);
      }),
    );
  }

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  group('post', () {
    test(
      'sends the batch body byte for byte and returns the raw ACK',
      () async {
        serve(
          (_) => json({
            'acknowledged': ['a', 'b'],
          }),
        );
        final events = [_event('a', ref: 'é🎵"\\'), _event('b')];
        final ack = await HistoryApi(
          api: client,
        ).post(HistoryUploadBatch(events));
        expect(ack, ['a', 'b']);
        final req = requests.single;
        expect(req.method, 'POST');
        expect(req.url.path, '/history');
        expect(utf8.decode(req.bodyBytes), _bodyOfTwo);
        expect(req.headers['content-type'], contains('application/json'));
      },
    );

    test('a response without an ACK list returns it as-is (null)', () async {
      serve((_) => json({'unexpected': true}));
      expect(
        await HistoryApi(api: client).post(HistoryUploadBatch([_event('a')])),
        isNull,
      );
    });

    // The POST is idempotent by event UUID, so it is
    // retried at transport level (and on a retryable status) with the same
    // bytes.
    test(
      'a transport error and a 503 are retried with the same body',
      () async {
        var calls = 0;
        requests = [];
        client = testApiClient(
          'http://srv',
          MockClient((req) async {
            requests.add(req);
            calls++;
            if (calls == 1) throw const SocketException('reset');
            if (calls == 2) return json({'detail': 'busy'}, 503);
            return json({
              'acknowledged': ['a'],
            });
          }),
        );
        final batch = HistoryUploadBatch([_event('a')]);
        expect(await HistoryApi(api: client).post(batch), ['a']);
        expect(requests, hasLength(3));
        for (final req in requests) {
          expect(req.body, _bodyOfA);
        }
      },
    );

    test('a 409 conflict is a typed ApiException', () async {
      serve(
        (_) => json({
          'detail': {
            'error': 'history_event_conflict',
            'message': 'conflict',
            'retryable': false,
            'conflicting_event_uuids': ['a'],
          },
        }, 409),
      );
      await expectLater(
        HistoryApi(api: client).post(HistoryUploadBatch([_event('a')])),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'status', 409)
              .having((e) => e.errorCode, 'code', 'history_event_conflict')
              .having((e) => e.details?['conflicting_event_uuids'], 'uuids', [
                'a',
              ]),
        ),
      );
    });
  });

  group('changes', () {
    test('requests after/limit and parses the page', () async {
      serve(
        (_) => json({
          'events': [
            {
              'event_uuid': 'x1',
              'revision': 7,
              'kind': 'play',
              'entity_type': 'track',
              'entity_ref': 't',
              'occurred_at': 1000,
              'seconds_played': 30,
              'track_length': null,
              'received_at': 2000,
            },
          ],
          'nextCursor': 7,
          'latestRevision': 9,
        }),
      );
      final page = await HistoryApi(api: client).changes(after: 5, limit: 50);
      final req = requests.single;
      expect(req.url.path, '/history/changes');
      expect(req.url.queryParameters, {'after': '5', 'limit': '50'});
      final e = page.events.single;
      expect(e.revision, 7);
      expect(e.receivedAt, 2000);
      expect(e.payload.eventUuid, 'x1');
      expect(e.payload.secondsPlayed, 30.0);
      expect(e.payload.secondsPlayed, isA<double>());
      expect(e.payload.trackLength, isNull);
      expect(page.nextCursor, 7);
      expect(page.latestRevision, 9);
    });

    test('the default limit is 200; a null nextCursor parses', () async {
      serve(
        (_) => json({
          'events': <dynamic>[],
          'nextCursor': null,
          'latestRevision': 0,
        }),
      );
      final page = await HistoryApi(api: client).changes(after: 0);
      expect(requests.single.url.queryParameters['limit'], '200');
      expect(page.events, isEmpty);
      expect(page.nextCursor, isNull);
    });

    for (final (label, body) in <(String, Object)>[
      (
        'events not a list',
        {
          'events': <dynamic, dynamic>{},
          'nextCursor': null,
          'latestRevision': 0,
        },
      ),
      ('missing latestRevision', {'events': <dynamic>[], 'nextCursor': null}),
      (
        'an event missing a field',
        {
          'events': [
            {'event_uuid': 'x', 'revision': 1},
          ],
          'nextCursor': null,
          'latestRevision': 1,
        },
      ),
      (
        'a wrong type',
        {
          'events': [
            {
              'event_uuid': 'x',
              'revision': '1',
              'kind': 'play',
              'entity_type': 'track',
              'entity_ref': 't',
              'occurred_at': 1,
              'seconds_played': null,
              'track_length': null,
              'received_at': 2,
            },
          ],
          'nextCursor': null,
          'latestRevision': 1,
        },
      ),
    ]) {
      test('a malformed page ($label) is a FormatException', () async {
        serve((_) => json(body));
        await expectLater(
          HistoryApi(api: client).changes(after: 0),
          throwsA(isA<FormatException>()),
        );
      });
    }
  });
}
