import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:http/http.dart' as http;

/// Asks the server for the track of [job], as a request that can be cancelled.
Future<http.StreamedResponse> askForTrack(
  ApiClient api,
  DownloadJob job, {
  required void Function(Future<void> Function() canceller) registerCanceller,
  required void Function() unregisterCanceller,
}) => throw UnimplementedError();
