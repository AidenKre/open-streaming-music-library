import 'package:http/http.dart' as http;

/// Sends every request with redirects off, so a 3xx answer comes back as it
/// is and cannot point a request somewhere else.
class NoRedirectClient extends http.BaseClient {
  NoRedirectClient(this._inner);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.followRedirects = false;
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
