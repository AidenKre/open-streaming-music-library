import 'dart:async';

import 'package:frontend/api/api_client.dart';
import 'package:frontend/playback/stream_uris.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:http/http.dart' as http;

/// The server sends nothing until the whole track is converted, and gives
/// itself ten minutes for that.
const _preparedTrack = RetryPolicy(silenceLimit: Duration(minutes: 12));

/// Asks the server for the track of [job]. The canceller registered for as
/// long as no answer has come ends the request with an
/// [http.RequestAbortedException].
Future<http.StreamedResponse> askForTrack(
  ApiClient api,
  DownloadJob job, {
  required void Function(Future<void> Function() canceller) registerCanceller,
  required void Function() unregisterCanceller,
}) async {
  final cancelled = Completer<void>();
  registerCanceller(() async {
    if (!cancelled.isCompleted) cancelled.complete();
  });
  try {
    return await api.getStream(
      buildTrackStreamUri(api.baseUrl, job.uuidId, quality: job.quality),
      policy:
          sendsMasterFile(
            quality: job.quality,
            masterCodec: job.track.codec,
            masterBitrateKbps: job.track.bitrateKbps,
          )
          ? RetryPolicy.standard
          : _preparedTrack,
      abortTrigger: cancelled.future,
    );
  } finally {
    unregisterCanceller();
  }
}
