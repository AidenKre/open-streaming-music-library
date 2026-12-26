import 'dart:async';

import 'package:frontend/api/authenticated_client.dart';
import 'package:http/http.dart' as http;
import 'package:riverpod/riverpod.dart';

/// A process-wide route to the live scope's token client. The cover-art disk
/// cache queues downloads process-wide and sends them later, so the token
/// decision must be made at the real send: its HTTP goes through [client],
/// which hands every request to the currently attached [AuthenticatedClient]
/// (it asks the permit at that moment). With no scope attached, a request is
/// withheld.
///
/// The cache runs only a few downloads at a time, so one that goes silent would
/// keep its place for good: a request that gets no byte for [_silenceLimit] is
/// given up.
class ScopeTokenRoute {
  static const _silenceLimit = Duration(seconds: 60);

  AuthenticatedClient? _current;
  late final http.Client _client = _RouteClient(this);

  /// Makes [c] the live scope's token client.
  void attach(AuthenticatedClient c) => _current = c;

  /// Clears the route, only if [c] is still the attached client.
  void detach(AuthenticatedClient c) {
    if (identical(_current, c)) _current = null;
  }

  /// One client per route; it sends through the attached token client.
  http.Client get client => _client;
}

class _RouteClient extends http.BaseClient {
  _RouteClient(this._route);
  final ScopeTokenRoute _route;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final current = _route._current;
    if (current == null) throw const TokenWithheldException();
    final givenUp = Completer<void>();
    // The cache only sends requests without a body.
    final response = await current
        .send(
          http.AbortableRequest(
            request.method,
            request.url,
            abortTrigger: givenUp.future,
          )..headers.addAll(request.headers),
        )
        .timeout(
          ScopeTokenRoute._silenceLimit,
          onTimeout: () {
            givenUp.complete();
            throw _silence;
          },
        );
    return http.StreamedResponse(
      response.stream.timeout(
        ScopeTokenRoute._silenceLimit,
        onTimeout: (picture) {
          picture
            ..addError(_silence)
            ..close();
          givenUp.complete();
        },
      ),
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      reasonPhrase: response.reasonPhrase,
    );
  }

  static final _silence = TimeoutException(
    'The server went silent',
    ScopeTokenRoute._silenceLimit,
  );

  @override
  void close() {}
}

/// The route for this container. The app overrides it with the process-wide
/// one that the cover-art disk cache uses.
final scopeTokenRouteProvider = Provider<ScopeTokenRoute>(
  (ref) => ScopeTokenRoute(),
);
