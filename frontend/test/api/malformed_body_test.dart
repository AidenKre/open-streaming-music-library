// A 2xx answer that is no JSON has a type of its own, by which the health
// check knows it. Its text says nothing about it.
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
  test('only a body that is no JSON is a malformed one, for a request and '
      'for the health check', () async {
    final page = _answering('<html>Sign in</html>', 203);
    await expectLater(
      page.getJson(['tracks']),
      throwsA(
        isA<MalformedBodyException>().having(
          (e) => e.statusCode,
          'statusCode',
          203,
        ),
      ),
    );
    final health = await page.healthCheck(retry: false);
    expect(
      (health.status, health.statusCode, health.bodyNotJson),
      (HealthStatus.serverError, 203, true),
    );

    // JSON that is no object, and an error with the words of a broken body.
    for (final (body, status) in [
      ('[1]', 200),
      ('Malformed JSON response: x', 500),
    ]) {
      final api = _answering(body, status);
      await expectLater(
        api.getJson(['tracks']),
        throwsA(
          allOf(isA<ApiException>(), isNot(isA<MalformedBodyException>())),
        ),
        reason: body,
      );
      final health = await api.healthCheck(retry: false);
      expect((health.statusCode, health.bodyNotJson), (status, false));
    }
  });
}
