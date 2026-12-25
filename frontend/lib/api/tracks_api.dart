import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/dto/get_changes_response_dto.dart';
import 'package:frontend/models/instance_stamp.dart';
import 'package:frontend/models/library_scope.dart';

class TracksApi {
  TracksApi({required ApiClient api}) : _apiClient = api;

  final ApiClient _apiClient;

  /// 200 tracks whose files are rewritten took 29 to 37 seconds on a fast
  /// server. A server that is still at work is not an app that is offline, and
  /// the edit outbox sends a batch again itself.
  static const _batchPolicy = RetryPolicy(
    maxAttempts: 1,
    perAttemptTimeout: Duration(minutes: 5),
    triggerOfflineHook: false,
  );

  /// Fetches the authoritative current state of a single track. Used to
  /// reconcile one track to server truth (e.g. conflict "take server") without
  /// a watermark-driven `/changes` pull. Surfaces 404/410 as `ApiException` so
  /// the caller can treat a gone track as a local delete.
  Future<ClientTrackDto> getTrack(String uuidId) async {
    final json = await _apiClient.getJson(['tracks', uuidId], retry: false);
    return ClientTrackDto.fromJson(json);
  }

  /// Fetches one page of the revision-based change stream for incremental
  /// sync. Pass the last applied revision as [afterRevision] (0 = full
  /// resync); page until the response's nextCursor is null.
  Future<GetChangesResponseDto> getChangesPage({
    int afterRevision = 0,
    int limit = 500,
  }) async {
    final query = <String, String>{
      'after_revision': afterRevision.toString(),
      'limit': limit.toString(),
    };

    final response = await _apiClient.getJsonResponse([
      'changes',
    ], query: query);
    return GetChangesResponseDto.fromJson(
      response.body,
      servedBy: instanceStampFrom(response.headers),
    );
  }

  /// Applies a metadata edit. [body] carries the touched fields plus
  /// `base_revision` and `write_mode`. Returns the parsed response
  /// (`uuid_id`, `revision`, `master_written`). `retry: true` retries only
  /// transport errors and the retryable statuses (5xx gateway errors, 408,
  /// 429); 409 (conflict) / 404 / 410 surface as `ApiException` for the
  /// caller.
  Future<Map<String, dynamic>> patchTrack(
    String uuidId,
    Map<String, dynamic> body,
  ) {
    return _apiClient.patchJson(['tracks', uuidId], body: body, retry: true);
  }

  /// Applies one edit to every track of an album or an artist, all or nothing.
  /// The server saves a large one in the background; [batchEditStatus] tells
  /// its result. It answers a batch id it has saved with the first result, so a
  /// batch whose answer was lost is sent again as it was.
  Future<BatchEditAnswer> batchEdit(BatchEdit edit) async {
    final answer = await _apiClient.postJson(
      ['tracks', 'batch-edit'],
      body: {
        ...edit.values,
        'batch_id': edit.batchId,
        ...switch (edit.target) {
          AlbumScope(:final albumId) => {'album_id': albumId},
          ArtistScope(:final artistId) => {'artist_id': artistId},
        },
        'tracks': [
          for (final track in edit.tracks)
            {'uuid_id': track.uuidId, 'base_revision': track.baseRevision},
        ],
        'write_mode': edit.writeMode.wire,
      },
      policy: _batchPolicy,
    );
    final isAccepted =
        answer['batch_id'] == edit.batchId && !answer.containsKey('tracks');
    return isAccepted ? const BatchEditRunning() : _savedBatch(answer);
  }

  /// Where the batch [batchId] stands. One the server refused in the background
  /// throws what [batchEdit] would have thrown, and an id it does not know a
  /// 404 `batch_edit_not_found`.
  Future<BatchEditAnswer> batchEditStatus(String batchId) async {
    final status = await _apiClient.getJson(['tracks', 'batch-edit', batchId]);
    if (status['status'] == 'saved') {
      return _savedBatch(
        status['result'] as Map<String, dynamic>,
        filesLeft: status['files_pending'] as int,
      );
    }
    return BatchEditRunning(
      progress:
          (status['tracks_prepared'] as int) / (status['track_count'] as int),
    );
  }

  static BatchEditSaved _savedBatch(
    Map<String, dynamic> result, {
    int? filesLeft,
  }) {
    final tracks = (result['tracks'] as List).cast<Map<String, dynamic>>();
    return BatchEditSaved(
      revisions: {
        for (final track in tracks)
          track['uuid_id'] as String: track['revision'] as int,
      },
      unwritten: {
        for (final track in tracks)
          if (!(track['master_written'] as bool)) track['uuid_id'] as String,
      },
      filesLeft: filesLeft,
    );
  }
}
