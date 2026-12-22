import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/cover_size.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';

void main() {
  late ApiClient api;

  test('coverArtUrl is the original picture, or a thumbnail by its width', () {
    api = testApiClient(
      'http://localhost:8000',
      MockClient((_) async => Response('', 500)),
    );
    const original = 'http://localhost:8000/cover_art/7';

    expect(api.coverArtUrl(7), original);
    expect(api.coverArtUrl(7, size: CoverSize.small), '$original?size=128');
    expect(api.coverArtUrl(7, size: CoverSize.large), '$original?size=512');
  });

  group('ApiClient.getJson', () {
    test('constructs correct URL with single path segment', () async {
      Uri? captured;
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async {
          captured = req.url;
          return Response(jsonEncode({}), 200);
        }),
      );

      await api.getJson(['artists']);

      expect(captured?.host, 'localhost');
      expect(captured?.port, 8000);
      expect(captured?.pathSegments, ['artists']);
    });

    test('constructs URL with multiple path segments', () async {
      Uri? captured;
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async {
          captured = req.url;
          return Response(jsonEncode({}), 200);
        }),
      );

      await api.getJson(['artists', 'Pink Floyd', 'albums']);

      expect(captured?.pathSegments, ['artists', 'Pink Floyd', 'albums']);
    });

    test('includes query parameters in URL', () async {
      Uri? captured;
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async {
          captured = req.url;
          return Response(jsonEncode({}), 200);
        }),
      );

      await api.getJson(['tracks'], query: {'limit': '100', 'cursor': 'abc'});

      expect(captured?.queryParameters['limit'], '100');
      expect(captured?.queryParameters['cursor'], 'abc');
    });

    test('omits query string when query is null', () async {
      Uri? captured;
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async {
          captured = req.url;
          return Response(jsonEncode({}), 200);
        }),
      );

      await api.getJson(['artists']);

      expect(captured?.hasQuery, isFalse);
    });

    test('sends Accept: application/json header by default', () async {
      Map<String, String>? capturedHeaders;
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async {
          capturedHeaders = req.headers;
          return Response(jsonEncode({}), 200);
        }),
      );

      await api.getJson(['tracks']);

      expect(capturedHeaders?['Accept'], 'application/json');
    });

    test('merges custom headers alongside default Accept header', () async {
      Map<String, String>? capturedHeaders;
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async {
          capturedHeaders = req.headers;
          return Response(jsonEncode({}), 200);
        }),
      );

      await api.getJson(
        ['tracks'],
        headers: {'Authorization': 'Bearer token123'},
      );

      expect(capturedHeaders?['Accept'], 'application/json');
      expect(capturedHeaders?['Authorization'], 'Bearer token123');
    });

    test('returns parsed JSON on 200 response', () async {
      api = testApiClient(
        'http://localhost:8000',
        MockClient(
          (req) async => Response(
            jsonEncode({
              'data': ['a', 'b'],
              'nextCursor': 'xyz',
            }),
            200,
          ),
        ),
      );

      final result = await api.getJson(['artists']);

      expect(result['data'], ['a', 'b']);
      expect(result['nextCursor'], 'xyz');
    });

    test('returns empty map for empty response body on 204', () async {
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async => Response('', 204)),
      );

      final result = await api.getJson(['tracks']);

      expect(result, isEmpty);
    });

    test('throws ApiException with correct statusCode on 404', () async {
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async => Response('Not Found', 404)),
      );

      expect(
        () => api.getJson(['missing']),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 404)
              .having((e) => e.message, 'message', 'Not Found'),
        ),
      );
    });

    test('throws ApiException on 500', () async {
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async => Response('Server Error', 500)),
      );

      expect(
        () => api.getJson(['tracks']),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500),
        ),
      );
    });
  });

  group('ApiClient.deleteJson', () {
    test('sends a DELETE request to the correct URL', () async {
      String? method;
      Uri? captured;
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async {
          method = req.method;
          captured = req.url;
          return Response(jsonEncode({'cancelled': true}), 200);
        }),
      );

      await api.deleteJson(['jobs', '42']);

      expect(method, 'DELETE');
      expect(captured?.pathSegments, ['jobs', '42']);
    });

    test('sets Accept but no Content-Type (DELETE sends no body)', () async {
      Map<String, String>? headers;
      String? body;
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async {
          headers = req.headers;
          body = req.body;
          return Response(jsonEncode({}), 200);
        }),
      );

      await api.deleteJson(['jobs', '1']);

      expect(headers?['Accept'], 'application/json');
      expect(
        headers?.keys.map((k) => k.toLowerCase()),
        isNot(contains('content-type')),
      );
      expect(body, isEmpty);
    });

    test('decodes the JSON response body', () async {
      api = testApiClient(
        'http://localhost:8000',
        MockClient(
          (req) async => Response(jsonEncode({'cancelled': false}), 200),
        ),
      );

      final result = await api.deleteJson(['jobs', '1']);

      expect(result, {'cancelled': false});
    });

    test('throws ApiException on 404', () async {
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async => Response('Not Found', 404)),
      );

      expect(
        () => api.deleteJson(['jobs', '999']),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 404),
        ),
      );
    });

    test(
      'defaults to retrying on transient failures (idempotent cancel)',
      () async {
        var calls = 0;
        api = testApiClient(
          'http://localhost:8000',
          MockClient((req) async {
            calls++;
            if (calls < 2) return Response('Service Unavailable', 503);
            return Response(jsonEncode({'cancelled': true}), 200);
          }),
        );

        final result = await api.deleteJson(['jobs', '1']);

        expect(calls, greaterThan(1));
        expect(result, {'cancelled': true});
      },
    );
  });

  // One private helper sits behind PUT, PATCH and POST: each keeps its verb,
  // its single-attempt default and the JSON body.
  group('ApiClient mutations with a JSON body', () {
    final verbs =
        <
          String,
          Future<Map<String, dynamic>> Function(ApiClient, {bool? retry})
        >{
          'PUT': (c, {retry}) => retry == null
              ? c.putJson(['x'], body: {'a': 1})
              : c.putJson(['x'], body: {'a': 1}, retry: retry),
          'PATCH': (c, {retry}) => retry == null
              ? c.patchJson(['x'], body: {'a': 1})
              : c.patchJson(['x'], body: {'a': 1}, retry: retry),
          'POST': (c, {retry}) => retry == null
              ? c.postJson(['x'], body: {'a': 1})
              : c.postJson(['x'], body: {'a': 1}, retry: retry),
        };

    for (final entry in verbs.entries) {
      test('${entry.key} sends its verb and the JSON body', () async {
        String? method;
        String? body;
        Map<String, String>? headers;
        api = testApiClient(
          'http://localhost:8000',
          MockClient((req) async {
            method = req.method;
            body = req.body;
            headers = req.headers;
            return Response(jsonEncode({'ok': true}), 200);
          }),
        );

        final result = await entry.value(api);

        expect(method, entry.key);
        expect(jsonDecode(body!), {'a': 1});
        expect(headers?['Accept'], 'application/json');
        expect(headers?['Content-Type'], contains('application/json'));
        expect(result, {'ok': true});
      });

      test('${entry.key} defaults to a single attempt', () async {
        var calls = 0;
        api = testApiClient(
          'http://localhost:8000',
          MockClient((req) async {
            calls++;
            return Response('Service Unavailable', 503);
          }),
        );

        await expectLater(entry.value(api), throwsA(isA<ApiException>()));
        expect(calls, 1);
      });

      test('${entry.key} retries a transient failure when asked', () async {
        var calls = 0;
        api = testApiClient(
          'http://localhost:8000',
          MockClient((req) async {
            calls++;
            if (calls < 2) return Response('Service Unavailable', 503);
            return Response(jsonEncode({'ok': true}), 200);
          }),
        );

        final result = await entry.value(api, retry: true);

        expect(calls, greaterThan(1));
        expect(result, {'ok': true});
      });
    }
  });

  group('ApiException', () {
    test('toString formats statusCode and message', () {
      final e = ApiException(422, 'Unprocessable Entity');
      expect(e.toString(), 'ApiException(422): Unprocessable Entity');
    });
  });

  // An empty 2xx answer comes from something in front of the
  // server, like a web page; a literal `{}` reads the
  // same to the client, so it counts as empty (the sign-in is kept).
  group('ApiClient.healthCheck', () {
    Future<HealthResult> healthOf(Response answer) => testApiClient(
      'http://localhost:8000',
      MockClient((req) async => answer),
    ).healthCheck(retry: false);

    for (final (name, body) in [('an empty 200', ''), ('a {} 200', '{}')]) {
      test('$name answer is a body that is not JSON', () async {
        final result = await healthOf(Response(body, 200));
        expect(result.status, HealthStatus.serverError);
        expect(result.bodyNotJson, isTrue);
      });
    }

    test("a JSON object that is not OSML's stays a JSON answer", () async {
      final result = await healthOf(Response('{"x":1}', 200));
      expect(result.status, HealthStatus.serverError);
      expect(result.bodyNotJson, isFalse);
    });

    test('a healthy answer is ok', () async {
      final result = await healthOf(Response('{"message":"Healthy"}', 200));
      expect(result.isOk, isTrue);
    });
  });
}
