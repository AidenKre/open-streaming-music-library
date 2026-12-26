import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';

/// A host that never answers. The connection limit works as in the SDK.
class _Unreachable implements HttpClient {
  int connections = 0;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    connections++;
    final connecting = Completer<HttpClientRequest>();
    final limit = connectionTimeout;
    if (limit != null) {
      Timer(
        limit,
        () => connecting.completeError(const SocketException('timed out')),
      );
    }
    return connecting.future;
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  _unreachableTests();
}

void _unreachableTests() {
  testWidgets('a server that cannot be reached is given up after ten seconds, '
      'however long its answer may take', (tester) async {
    final host = _Unreachable();
    final transport = HttpOverrides.runZoned(
      newTransport,
      createHttpClient: (_) => host,
    );
    final api = testApiClient('http://s', transport);
    var offline = 0;
    api.addNetworkFailureListener(() => offline++);
    Object? error;
    unawaited(
      api
          .getStream(
            Uri.parse('http://s/x'),
            policy: const RetryPolicy(silenceLimit: Duration(minutes: 12)),
          )
          .then<void>((_) {}, onError: (Object e) => error = e),
    );

    await tester.pump(const Duration(seconds: 9));
    expect(host.connections, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(host.connections, 2);
    await tester.pump(const Duration(seconds: 19));
    expect(error, isNull);
    await tester.pump(const Duration(seconds: 1));

    expect(
      error,
      isA<NetworkException>().having((e) => e.attemptsMade, 'attempts', 3),
    );
    expect((host.connections, offline), (3, 1));
  });
}
