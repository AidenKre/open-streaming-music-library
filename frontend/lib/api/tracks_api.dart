import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/dto/batch_edit_dtos.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/dto/get_changes_response_dto.dart';
import 'package:frontend/models/dto/json_fields.dart';
import 'package:frontend/models/instance_stamp.dart';
import 'package:frontend/models/library_scope.dart';

class TracksApi {
  TracksApi({required ApiClient api}) : _apiClient = api;

  final ApiClient _apiClient;

  /// The server can wait for its turn twice before it rewrites the file, which
  /// takes longer than one ordinary attempt may. The edit outbox holds a
  /// waiting sync meanwhile and sends the edit again itself, so a silent server
  /// is not tried again at once.
  static const _editPolicy = RetryPolicy(
    silenceLimit: Duration(seconds: 30),
    retryAfterSilence: false,
  );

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

  /// The most tracks the server takes in one [getTracks].
  static const lookupLimit = 50;

  /// [getTrack] for many tracks, at most [lookupLimit], in one request. One
  /// that is gone on the server is left out; only the music server can say so,
  /// so an answer without its stamp that leaves one out is an [ApiException].
  Future<List<ClientTrackDto>> getTracks(Iterable<String> uuidIds) async {
    final asked = [...uuidIds];
    final response = await _apiClient.getJsonResponse(
      ['tracks', 'lookup'],
      postBody: {'uuid_ids': asked},
      policy: RetryPolicy.noRetry,
    );
    final tracks = [
      for (final track in jsonList(response.body, 'tracks'))
        ClientTrackDto.fromJson(jsonObject(track, 'a tracks entry')),
    ];
    if (instanceStampFrom(response.headers) == null &&
        tracks.length < asked.length) {
      throw ApiException(200, 'Tracks left out by another than the server');
    }
    return tracks;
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

  /// Applies a metadata edit. [body] carries the touched fields plus
  /// `base_revision` and `write_mode`. Returns the parsed response
  /// (`uuid_id`, `revision`, `master_written`, `master_pending`). Only
  /// transport errors and the retryable statuses (5xx gateway errors, 408, 429)
  /// are retried; 409 (conflict) / 404 / 410 surface as `ApiException` for the
  /// caller.
  Future<Map<String, dynamic>> patchTrack(
    String uuidId,
    Map<String, dynamic> body,
  ) {
    return _apiClient.patchJson(
      ['tracks', uuidId],
      body: body,
      policy: _editPolicy,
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
