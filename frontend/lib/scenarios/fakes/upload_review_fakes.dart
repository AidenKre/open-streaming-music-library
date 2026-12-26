import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/preview_engine.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

/// Two files of one upload that wait for their review, kept in memory. The
/// first has the same audio as a track of the library and as a file of the
/// upload. An import is done at once, and nothing sounds.
class ScenarioUploadReview implements UploadReview {
  ScenarioUploadReview({this.failsOnce = false});

  /// Whether the first read of the files fails.
  bool failsOnce;

  final _files = [_file('late-rain', _match), _file('low-hour', const [])];
  final _drafts = <String, MetadataEdit>{};
  final _chosen = <String, Set<DuplicateGroup>>{};
  final _states = StreamController<List<UploadIntentRecord>>.broadcast();
  final _done = <String, UploadIntentRecord>{};

  List<Override> get overrides => [
    uploadReviewProvider.overrideWithValue(this),
    uploadReviewIntentsProvider.overrideWithValue((_) => _states.stream),
    uploadsOverviewProvider.overrideWithValue(_overview),
    serverBlockedProvider.overrideWithValue(ServerBlockedReason.none),
    offlineModeProvider.overrideWithBuild((_, _) => false),
    syncLineProvider.overrideWithValue(const NoSyncLine()),
    libraryTrackProvider.overrideWith((ref, uuid) => Stream.value(null)),
    audioSessionPortProvider.overrideWithValue(_SilentSession()),
    previewSourceUrisProvider.overrideWithValue(_MadeUpUris()),
    previewEngineFactoryProvider.overrideWithValue(_SilentEngine.new),
  ];

  static const _overview = UploadsOverview(
    availability: UploadsAvailability.available,
    counts: UploadCounts(
      total: 2,
      inProgress: 0,
      readyForReview: 2,
      needsAttention: 0,
      done: 0,
      cancelled: 0,
      expired: 0,
    ),
  );

  @override
  Future<List<UploadItem>> snapshot(
    String batchUuid, {
    Set<String> keep = const {},
  }) async {
    if (failsOnce) {
      failsOnce = false;
      throw StateError('The files are not there.');
    }
    return [..._files];
  }

  @override
  Future<UploadItem> item(String itemUuid) async =>
      _files.firstWhere((file) => file.itemUuid == itemUuid);

  @override
  Future<Uint8List?> pictureOf(String itemUuid) async => null;

  @override
  Future<MetadataEdit> draftOf(String itemUuid) async =>
      _drafts[itemUuid] ?? const MetadataEdit.empty();

  @override
  Future<void> saveDraft(String itemUuid, MetadataEdit edit) async =>
      _drafts[itemUuid] = edit;

  @override
  Future<void> confirm(
    UploadItem item,
    MetadataEdit edits, {
    required bool writeTags,
  }) async => _end(item.itemUuid, 'imported');

  @override
  Future<void> skip(UploadItem item) async => _end(item.itemUuid, 'imported');

  @override
  Future<void> cancel(String itemUuid) async => _end(itemUuid, 'cancelled');

  @override
  void chooseDuplicates(UploadItem item, DuplicateGroup group) =>
      (_chosen[item.itemUuid] ??= {}).add(group);

  @override
  Set<DuplicateGroup> chosenDuplicates(UploadItem item) =>
      _chosen[item.itemUuid] ?? const {};

  @override
  Future<void> resolveDuplicate(UploadItem item, String trackUuid) async =>
      _end(item.itemUuid, 'duplicate');

  void _end(String uuid, String state) {
    _done[uuid] = UploadIntentRecord(
      itemUuid: uuid,
      batchUuid: _batch,
      parentItemUuid: null,
      selectionIndex: 0,
      displayName: '$uuid.flac',
      lastState: state,
      lastErrorCode: null,
      lastErrorRetryable: null,
      operationUuid: null,
      transferOperationUuid: null,
      reviewGeneration: null,
      draftJson: null,
      descriptor: null,
      expectedLength: null,
      expectedSha256: null,
      runId: null,
      sourcePath: null,
      localBindingId: 'scenario',
      createdAtMs: 0,
      updatedAtMs: 0,
    );
    _states.add([..._done.values]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _batch = 'scenario-batch';

const _match = [
  {
    'subject_kind': 'library_track',
    'track_uuid': 'scenario-track',
    'kind': 'exact',
    'band': 'exact',
    'available': true,
    'track': {
      'title': 'Late Rain',
      'album': 'Signal Drift',
      'duration_s': 222.0,
    },
  },
  {
    'subject_kind': 'staged_item',
    'item_uuid': 'other-item',
    'kind': 'exact',
    'band': 'exact',
    'available': true,
    'staged_item': {'filename': 'Late Rain.flac', 'batch_uuid': _batch},
  },
];

UploadItem _file(String uuid, List<Map<String, Object?>> matches) =>
    UploadItem.fromJson({
      'item_uuid': uuid,
      'batch_uuid': _batch,
      'filename': '$uuid.flac',
      'selection_index': 0,
      'member_order_key': '',
      'state': 'review_ready',
      'expected_bytes': 3,
      'received_bytes': 3,
      'review_version': 1,
      'created_at': 1,
      'updated_at': 1,
      'tag_write_supported': true,
      'duplicate_check': {
        'version': 1,
        'status': 'complete',
        'no_duplicates_found': matches.isEmpty,
        'exact': _checked,
        'fingerprint': _checked,
        'matches': matches,
      },
      'detected_metadata': {
        'v': 1,
        'tags': {
          'title': uuid == 'late-rain' ? 'Late Rain' : 'Low Hour',
          'artist': 'The Quiet Engines',
          'album': 'Signal Drift',
          'year': 2018,
          'track_number': uuid == 'late-rain' ? 4 : 5,
        },
      },
    });

const _checked = {
  'subject_state': 'current',
  'library_pending': 0,
  'library_failed': 0,
  'library_not_comparable': 0,
};

class _SilentSession implements AudioSessionPort {
  @override
  Stream<AudioSessionEvent> get events => const Stream.empty();
}

/// Every file can be asked for, at an address that is never read.
class _MadeUpUris implements PreviewSourceUris {
  @override
  Future<PreviewUriResolution> resolve(PreviewSource source) async =>
      PreviewUriResolution.playable(Uri(scheme: 'scenario'));
}

/// Loads at once and makes no sound.
class _SilentEngine implements PreviewEngine {
  @override
  Future<Duration?> load(Uri uri) async => null;

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> stop() async {}

  @override
  Stream<EngineTransportState> get transportStates => const Stream.empty();

  @override
  Stream<Duration> get positions => const Stream.empty();

  @override
  void dispose() {}
}
