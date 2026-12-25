import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:riverpod/riverpod.dart';

/// What the server says of a track: the HTTP status, null when there was no
/// answer, and the version and codec of the track's file, null when not told.
typedef TrackAnswer = ({int? status, int? fileVersion, String? codec});

/// What a source failure means. [newVersion] and [newCodec] are of the file
/// that the server has now, only with [SourceFailureKind.replacedOnServer].
typedef SourceFailureVerdict = ({
  SourceFailureKind kind,
  int? newVersion,
  String? newCodec,
});

/// Decides what a source failure means (decide-only, like the
/// target resolver). The plugin's error carries no HTTP status, so:
///  * [SourceFailureKind.missingLocalFile] only after an async stat finds
///    the recorded file absent, [SourceFailureKind.damagedLocalFile] when
///    it is present (it failed to play);
///  * [SourceFailureKind.gone] only after an authoritative check: the
///    track's sync tombstone (no longer in the local catalog) or a 404/410
///    from a bounded `GET /tracks/{uuid}`;
///  * otherwise [SourceFailureKind.transient] (offline, no answer, server
///    error) or [SourceFailureKind.unknown]. Neither auto-skips.
class SourceFailureClassifier {
  SourceFailureClassifier({
    required this.fileExists,
    required this.trackKnownLocally,
    required this.askTrack,
    required this.isOffline,
  });
  final Future<bool> Function(String path) fileExists;
  final Future<bool> Function(String trackUuid) trackKnownLocally;

  /// The answer to `GET /tracks/{uuid}`.
  final Future<TrackAnswer> Function(String trackUuid) askTrack;
  final bool Function() isOffline;

  /// [filePath] is the file that was played, null for a stream, and
  /// [streamedVersion] the version of the server's file the stream was of.
  Future<SourceFailureVerdict> classify({
    required String trackUuid,
    required String? filePath,
    required int? streamedVersion,
    required bool uncertain,
  }) async {
    // Without a settled identity nothing can be confirmed.
    if (uncertain) return _verdict(SourceFailureKind.unknown);
    if (filePath != null && filePath.isNotEmpty) {
      // A file on disk that failed to play is a suspected damaged download.
      // The plugin gives no portable decode error, so this is
      // only "present but failed": playback marks it damaged only with
      // evidence and never deletes the file, so a
      // misjudged one costs only a stream or a skip.
      return _verdict(
        await fileExists(filePath)
            ? SourceFailureKind.damagedLocalFile
            : SourceFailureKind.missingLocalFile,
      );
    }
    if (!await trackKnownLocally(trackUuid)) {
      return _verdict(SourceFailureKind.gone);
    }
    if (isOffline()) return _verdict(SourceFailureKind.transient);
    final answer = await askTrack(trackUuid);
    // Only a newer file explains the failure: loading the same one again would
    // fail again, without an end.
    if (isOlderFile(streamedVersion, answer.fileVersion)) {
      return (
        kind: SourceFailureKind.replacedOnServer,
        newVersion: answer.fileVersion,
        newCodec: null,
      );
    }
    return _verdict(switch (answer.status) {
      404 || 410 => SourceFailureKind.gone,
      null || >= 500 => SourceFailureKind.transient,
      _ => SourceFailureKind.unknown,
    });
  }

  static SourceFailureVerdict _verdict(SourceFailureKind kind) =>
      (kind: kind, newVersion: null, newCodec: null);
}

/// The bounded authoritative check (5 s), through the existing
/// `TracksApi.getTrack` (the take-server path uses the same request).
@visibleForTesting
Future<TrackAnswer> askTrackVia(
  TracksApi api,
  String trackUuid, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  try {
    final track = await api.getTrack(trackUuid).timeout(timeout);
    return (status: 200, fileVersion: track.fileVersion, codec: null);
  } on ApiException catch (error) {
    return (status: error.statusCode, fileVersion: null, codec: null);
  } catch (_) {
    // Timeout, network failure: no answer.
    return (status: null, fileVersion: null, codec: null);
  }
}

final sourceFailureClassifierProvider = Provider<SourceFailureClassifier>(
  (ref) => SourceFailureClassifier(
    fileExists: (path) => File(path).exists(),
    trackKnownLocally: (uuid) async =>
        (await ref.read(databaseProvider).getTrackByUuid(uuid)).isNotEmpty,
    askTrack: (uuid) => askTrackVia(ref.read(tracksApiProvider), uuid),
    isOffline: () => ref.read(offlineModeProvider),
  ),
);
