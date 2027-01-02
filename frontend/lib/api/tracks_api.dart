import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/dto/batch_edit_dtos.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/dto/get_changes_response_dto.dart';
import 'package:frontend/models/dto/json_fields.dart';
import 'package:frontend/models/instance_stamp.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';

/// The server saved the edit of one track, which made [revision] of it. Whether
/// its file holds the edit, or is still to be written, is null when the answer
/// does not say: an older server leaves out the second.
typedef SavedTrackEdit = ({
  int revision,
  bool? isFileWritten,
  bool? isFileWritePending,
});

class TracksApi {
  TracksApi({required ApiClient api}) : _apiClient = api;

  final ApiClient _apiClient;

  /// 200 tracks whose files are rewritten took 29 to 37 seconds on a fast
  /// server. A server that is still at work is not an app that is offline, and
  /// the edit outbox sends a batch, and asks about one, again itself.
  static const _batchPolicy = RetryPolicy(
    maxAttempts: 1,
    silenceLimit: Duration(minutes: 5),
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
  /// resync) with the [startMark] stored with it; page until the response's
  /// nextCursor is null.
  Future<GetChangesResponseDto> getChangesPage({
    int afterRevision = 0,
    String? startMark,
    int limit = 500,
  }) async {
    final query = <String, String>{
      'after_revision': afterRevision.toString(),
      'limit': limit.toString(),
      'start_mark': ?startMark,
    };

    final response = await _apiClient.getJsonResponse([
      'changes',
    ], query: query);
    return GetChangesResponseDto.fromJson(
      response.body,
      servedBy: instanceStampFrom(response.headers),
    );
  }

  /// Gives the track [uuidId] the [values] of an edit, where null clears a
  /// field. The edit was made on [baseRevision], null when unknown. A transport
  /// error and the retryable statuses (5xx gateway errors, 408, 429) are tried
  /// again; 409 (conflict), 404 and 410 surface as `ApiException`.
  Future<SavedTrackEdit> patchTrack(
    String uuidId, {
    required Map<String, Object?> values,
    required int? baseRevision,
    required EditWriteMode writeMode,
  }) async {
    final answer = await _apiClient.patchJson(
      ['tracks', uuidId],
      body: {
        ...values,
        'base_revision': baseRevision,
        'write_mode': writeMode.wire,
      },
      retry: true,
    );
    return (
      revision: jsonInt(answer, 'revision'),
      isFileWritten: jsonBoolOrNull(answer, 'master_written'),
      isFileWritePending: jsonBoolOrNull(answer, 'master_pending'),
    );
  }

  /// Applies one edit to every track of an album or an artist, all or nothing.
  /// The server saves a large one in the background; [batchEditStatus] tells
  /// its result. It answers a batch id it has saved with the first result, so a
  /// batch whose answer was lost is sent again as it was.
  Future<BatchEditAnswer> batchEdit(BatchEdit edit) async {
    final answer = await _apiClient.postJson(
      ['tracks', 'batch-edit'],
      body: {
        ...switch (edit) {
          BatchFieldsEdit(:final values) => values,
          ArtistRename(:final newName, :final mergeWith) => {
            'new_artist_name': newName,
            'expected_merge_artist_id': mergeWith?.artistId,
          },
        },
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
    return batchEditAnswerFromJson(answer, batchId: edit.batchId);
  }

  /// Where the batch [batchId] stands. An error that this throws is about the
  /// question alone, but for the 404 `batch_edit_not_found` of an id the
  /// server does not know. The answer for a saved batch lists each of its
  /// tracks, so on a slow connection it can take minutes.
  Future<BatchEditStatus> batchEditStatus(String batchId) async {
    final response = await _apiClient.getJsonResponse([
      'tracks',
      'batch-edit',
      batchId,
    ], policy: _batchPolicy);
    return batchEditStatusFromJson(
      response.body,
      servedBy: instanceStampFrom(response.headers),
    );
  }
}
