import 'package:http/http.dart' as http;

/// Sends a GET and follows its redirects only on the same host, and never
/// from https to http: any other target is not asked.
class SameHostRedirects extends http.BaseClient {
  SameHostRedirects(this._inner, Uri asked) : answeredAt = asked;

  final http.Client _inner;

  /// Where the last request ended after its redirects.
  Uri answeredAt;

  /// The target that was not asked; null when every redirect was followed.
  Uri? refusedTarget;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw UnimplementedError();
}
