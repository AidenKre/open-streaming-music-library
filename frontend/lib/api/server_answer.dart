import 'package:http/http.dart' as http;

/// Cancels the body of an [answer] nobody will read.
void closeAnswer(http.StreamedResponse answer) => throw UnimplementedError();

/// Sends one request and returns its answer as soon as it begins.
Future<http.StreamedResponse> openAnswer(
  http.Client client,
  String method,
  Uri uri, {
  Map<String, String>? headers,
  String? body,
  required Duration silenceLimit,
  Future<void>? abortTrigger,
}) => throw UnimplementedError();

/// Reads the whole of an [answer].
Future<http.Response> readAnswer(
  http.StreamedResponse answer, {
  required Duration silenceLimit,
}) => throw UnimplementedError();
