import 'package:http/http.dart' as http;

/// Sends a GET and follows its redirects only on the same host, and never
/// from https to http: any other target is not asked, and the send fails.
class SameHostRedirects extends http.BaseClient {
  SameHostRedirects(this._inner);

  final http.Client _inner;

  /// The address that gave the last answer.
  late Uri answeredAt;

  /// The target that was not asked; null when every redirect was followed.
  Uri? refusedTarget;

  static const _redirectCodes = {301, 302, 303, 307, 308};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    var next = request;
    for (var hops = 0; hops <= request.maxRedirects; hops++) {
      // The transport's own redirects go to any host.
      next.followRedirects = false;
      final response = await _inner.send(next);
      answeredAt = next.url;
      final location = response.headers['location'];
      if (location == null || !_redirectCodes.contains(response.statusCode)) {
        return response;
      }
      await response.stream.drain<void>();
      final target = next.url.resolve(location);
      if (!_mayFollow(next.url, target)) {
        refusedTarget = target;
        throw http.ClientException('Redirect not followed', target);
      }
      next = http.Request('GET', target)..headers.addAll(request.headers);
    }
    throw http.ClientException('Too many redirects', request.url);
  }

  static bool _mayFollow(Uri from, Uri to) =>
      from.host == to.host && (!from.isScheme('https') || to.isScheme('https'));
}
