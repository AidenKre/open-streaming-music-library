// A 2xx answer that cannot be read has a type of its own, by which the health
// check knows it. The text of an error answer says nothing about it.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';

ApiClient _answering(String body, int status) => testApiClient(
  'http://test',
  MockClient((_) async => Response(body, status)),
);

void main() {
  _typeTests();
}

void _typeTests() {
  test('a success that is no JSON, or JSON that is no object, is a malformed '
      'body, for a request and for the health check', () async {
    for (final (body, status) in [
      ('<html>Sign in</html>', 203),
      ('[1]', 200),
      ('"ok"', 201),
      ('null', 202),
    ]) {
      final api = _answering(body, status);
      await expectLater(
        api.getJson(['tracks']),
        throwsA(
          isA<MalformedBodyException>().having(
            (e) => e.statusCode,
            'statusCode',
            status,
          ),
        ),
        reason: body,
      );
      final health = await api.healthCheck(retry: false);
      expect(
        (health.status, health.statusCode, health.bodyNotJson),
        (HealthStatus.serverError, status, true),
        reason: body,
      );
    }

    // An error answer with the words of a broken body is none.
    final api = _answering('Malformed JSON response: x', 500);
    await expectLater(
      api.getJson(['tracks']),
      throwsA(allOf(isA<ApiException>(), isNot(isA<MalformedBodyException>()))),
    );
    final health = await api.healthCheck(retry: false);
    expect((health.statusCode, health.bodyNotJson), (500, false));
  });
}
