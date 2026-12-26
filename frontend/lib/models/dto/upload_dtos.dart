/// Upload API DTOs: what the app reads of the server's answers, and the bodies
/// it sends (`backend/app/models/uploads.py`). Wire names are snake_case,
/// times are in unix seconds. Parsing ignores unknown fields; a required field
/// that is missing or of the wrong type is a [FormatException]; a nullable
/// field keeps null as unknown (never 0).
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:frontend/models/dto/json_fields.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/upload_item_state.dart';

/// An item's last error.
class UploadItemError {
  const UploadItemError({required this.code, this.retryable});
  final String code;

  /// Null: the server didn't say.
  final bool? retryable;
}

/// Why the server holds an item for review (`upload_items.hold_reason`).
enum UploadHoldReason {
  needsTags('needs_tags'),
  checkIncomplete('check_incomplete'),
  importFailed('import_failed'),
  sameAudioOtherTags('same_audio_other_tags');

  const UploadHoldReason(this.wire);
  final String wire;

  /// The unknown reasons already logged: each poll parses a held item again.
  static final _logged = <String>{};

  /// Null for an absent value and for one this app does not know (that one
  /// leaves a single diagnostic line, the first time it is read).
  static UploadHoldReason? fromWire(Object? v) {
    if (v == null) return null;
    for (final r in values) {
      if (r.wire == v) return r;
    }
    if (_logged.add('$v')) debugPrint('Unknown upload hold reason ignored: $v');
    return null;
  }
}

/// `GET /tracks/uploads/items/{item}` and every item list entry.
class UploadItem {
  const UploadItem({
    required this.itemUuid,
    required this.batchUuid,
    required this.parentItemUuid,
    required this.filename,
    required this.selectionIndex,
    required this.rawState,
    required this.expectedBytes,
    required this.reviewVersion,
    required this.error,
    required this.duplicateCheck,
    this.skippedMembers,
    this.detectedMetadata,
    this.tagWriteSupported,
    this.resultTrackUuid,
    this.conflictMatches,
    this.holdReason,
  });

  factory UploadItem.fromJson(Object? json) {
    final m = jsonObject(json, 'upload item');
    final Map<String, dynamic>? err = m['error'] == null
        ? null
        : jsonObject(m['error'], 'error');
    final retryable = err?['retryable'];
    if (retryable != null && retryable is! bool) {
      throw const FormatException('retryable must be a boolean or null');
    }
    final detected = m['detected_metadata'];
    final conflicts = m['conflict_matches'];
    return UploadItem(
      itemUuid: jsonString(m, 'item_uuid'),
      batchUuid: jsonString(m, 'batch_uuid'),
      parentItemUuid: jsonStringOrNull(m, 'parent_item_uuid'),
      filename: jsonString(m, 'filename'),
      selectionIndex: jsonInt(m, 'selection_index'),
      rawState: jsonString(m, 'state'),
      expectedBytes: jsonIntOrNull(m, 'expected_bytes'),
      reviewVersion: jsonInt(m, 'review_version'),
      error: err == null
          ? null
          : UploadItemError(
              code: jsonString(err, 'code'),
              retryable: retryable as bool?,
            ),
      duplicateCheck: m['duplicate_check'] == null
          ? null
          : DuplicateCheck.fromJson(m['duplicate_check']),
      skippedMembers: jsonIntOrNull(m, 'skipped_members'),
      detectedMetadata: detected == null
          ? null
          : DetectedMetadata.fromJson(detected),
      tagWriteSupported: jsonBoolOrNull(m, 'tag_write_supported'),
      resultTrackUuid: jsonStringOrNull(m, 'result_track_uuid'),
      conflictMatches: conflicts == null
          ? null
          : [
              for (final x in jsonList(m, 'conflict_matches'))
                DuplicateMatch.fromJson(x),
            ],
      holdReason: UploadHoldReason.fromWire(m['hold_reason']),
    );
  }

  final String itemUuid;
  final String batchUuid;
  final String? parentItemUuid;
  final String filename;
  final int selectionIndex;

  /// The state exactly as the server sent it.
  final String rawState;
  UploadItemState get state => UploadItemState.of(rawState);
  final int? expectedBytes;
  final int reviewVersion;
  final UploadItemError? error;

  /// Null: not checked yet (or a server without the field).
  final DuplicateCheck? duplicateCheck;

  /// ZIP parents: members skipped on expansion. Null: unknown, never 0.
  final int? skippedMembers;

  /// Null: not detected yet (or a server without the field).
  final DetectedMetadata? detectedMetadata;

  /// Null: unknown, neither supported nor unsupported.
  final bool? tagWriteSupported;

  /// The track an imported (or duplicate-closed) item resulted in.
  final String? resultTrackUuid;

  /// The library tracks a `duplicate_conflict` item conflicts with.
  final List<DuplicateMatch>? conflictMatches;

  /// Why a held item waits; null when it is not held (or the server did not
  /// say, or said something this app does not know).
  final UploadHoldReason? holdReason;

  /// What a stored request record keeps of the item: its readers read the
  /// state only, and a record is kept for up to 30 days.
  Map<String, dynamic> toReceipt() => {
    'item_uuid': itemUuid,
    'state': rawState,
    'review_version': reviewVersion,
  };
}

/// The server's count of a batch's items by group (`UploadTallyOut`).
class UploadTally {
  const UploadTally({
    required this.imported,
    required this.skipped,
    required this.needReview,
    required this.failed,
    required this.waitingToCheck,
    required this.queued,
    required this.uploading,
    required this.importing,
    required this.cancelled,
    required this.expired,
  });

  /// The tally of no files.
  static const none = UploadTally(
    imported: 0,
    skipped: 0,
    needReview: 0,
    failed: 0,
    waitingToCheck: 0,
    queued: 0,
    uploading: 0,
    importing: 0,
    cancelled: 0,
    expired: 0,
  );

  /// Null for an absent or non-object value and for a key that is missing
  /// or not an int of at least 0: a count that is not known is never 0.
  static UploadTally? fromJson(Object? json) {
    if (json is! Map) return null;
    final imported = jsonCountOrNull(json, 'imported');
    final skipped = jsonCountOrNull(json, 'skipped');
    final needReview = jsonCountOrNull(json, 'need_review');
    final failed = jsonCountOrNull(json, 'failed');
    final waitingToCheck = jsonCountOrNull(json, 'waiting_to_check');
    final queued = jsonCountOrNull(json, 'queued');
    final uploading = jsonCountOrNull(json, 'uploading');
    final importing = jsonCountOrNull(json, 'importing');
    final cancelled = jsonCountOrNull(json, 'cancelled');
    final expired = jsonCountOrNull(json, 'expired');
    if (imported == null ||
        skipped == null ||
        needReview == null ||
        failed == null ||
        waitingToCheck == null ||
        queued == null ||
        uploading == null ||
        importing == null ||
        cancelled == null ||
        expired == null) {
      return null;
    }
    return UploadTally(
      imported: imported,
      skipped: skipped,
      needReview: needReview,
      failed: failed,
      waitingToCheck: waitingToCheck,
      queued: queued,
      uploading: uploading,
      importing: importing,
      cancelled: cancelled,
      expired: expired,
    );
  }

  final int imported;
  final int skipped;
  final int needReview;
  final int failed;
  final int waitingToCheck;
  final int queued;
  final int uploading;
  final int importing;
  final int cancelled;
  final int expired;

  /// The sum of the ten groups.
  int get total =>
      imported +
      skipped +
      needReview +
      failed +
      waitingToCheck +
      queued +
      uploading +
      importing +
      cancelled +
      expired;

  UploadTally operator +(UploadTally o) => UploadTally(
    imported: imported + o.imported,
    skipped: skipped + o.skipped,
    needReview: needReview + o.needReview,
    failed: failed + o.failed,
    waitingToCheck: waitingToCheck + o.waitingToCheck,
    queued: queued + o.queued,
    uploading: uploading + o.uploading,
    importing: importing + o.importing,
    cancelled: cancelled + o.cancelled,
    expired: expired + o.expired,
  );
}

/// A batch summary (`GET /tracks/uploads/{batch}` and list entries).
class UploadBatch {
  const UploadBatch({
    required this.batchUuid,
    required this.label,
    required this.createdAt,
    required this.updatedAt,
    required this.itemCount,
    required this.stateCounts,
    this.tally,
    this.importFailed,
  });

  factory UploadBatch.fromJson(Object? json) {
    final m = jsonObject(json, 'upload batch');
    final counts = m['state_counts'];
    if (counts is! Map) {
      throw const FormatException('state_counts must be an object');
    }
    final stateCounts = <String, int>{};
    for (final e in counts.entries) {
      final k = e.key;
      final v = e.value;
      if (k is! String || v is! int) {
        throw const FormatException('state_counts entries must be ints');
      }
      stateCounts[k] = v;
    }
    return UploadBatch(
      batchUuid: jsonString(m, 'batch_uuid'),
      label: jsonStringOrNull(m, 'label'),
      createdAt: jsonInt(m, 'created_at'),
      updatedAt: jsonInt(m, 'updated_at'),
      itemCount: jsonInt(m, 'item_count'),
      stateCounts: stateCounts,
      tally: UploadTally.fromJson(m['tally']),
      importFailed: jsonCountOrNull(m, 'failed_imports'),
    );
  }

  final String batchUuid;
  final String? label;

  /// Unix seconds.
  final int createdAt;
  final int updatedAt;
  final int itemCount;

  /// Per raw state, non-zero counts only (as the server sends them).
  final Map<String, int> stateCounts;

  /// The server's tally; null when absent or not fully known.
  final UploadTally? tally;

  /// Items waiting in `review_ready` after a failed automatic import
  /// (`failed_imports`); null = unknown.
  final int? importFailed;
}

/// `GET /tracks/uploads?after=&limit=`.
class UploadBatchPage {
  const UploadBatchPage({required this.batches, required this.nextAfter});
  factory UploadBatchPage.fromJson(Object? json) {
    final m = jsonObject(json, 'batch page');
    return UploadBatchPage(
      batches: [
        for (final b in jsonList(m, 'batches')) UploadBatch.fromJson(b),
      ],
      nextAfter: jsonStringOrNull(m, 'next_after'),
    );
  }
  final List<UploadBatch> batches;

  /// Opaque cursor; null on the last page.
  final String? nextAfter;
}

/// `GET /tracks/uploads/{batch}/items?after=&limit=`.
class UploadItemPage {
  const UploadItemPage({required this.items, required this.nextAfter});
  factory UploadItemPage.fromJson(Object? json) {
    final m = jsonObject(json, 'item page');
    return UploadItemPage(
      items: [for (final i in jsonList(m, 'items')) UploadItem.fromJson(i)],
      nextAfter: jsonStringOrNull(m, 'next_after'),
    );
  }
  final List<UploadItem> items;
  final String? nextAfter;
}

/// The allocation answer (201 new, 200 exact replay).
class AllocationResult {
  const AllocationResult({required this.batch});
  factory AllocationResult.fromJson(Object? json) => AllocationResult(
    batch: UploadBatch.fromJson(jsonObject(json, 'allocation result')['batch']),
  );
  final UploadBatch batch;
}

/// One file of an allocation (`{item_uuid, filename, byte_length, sha256}`).
/// [filename] is the display name; a local path is never sent.
class AllocationItem {
  const AllocationItem({
    required this.itemUuid,
    required this.filename,
    required this.byteLength,
    required this.sha256,
  });
  final String itemUuid;
  final String filename;
  final int byteLength;
  final String sha256;
}

/// `POST /tracks/uploads` body. A null label is left out (the server treats
/// absent and null alike).
class AllocationRequest {
  const AllocationRequest({
    required this.batchUuid,
    this.label,
    required this.items,
    this.autoImport = false,
    this.importDuplicates = false,
  }) : assert(autoImport || !importDuplicates, 'the server refuses it');
  final String batchUuid;
  final String? label;
  final List<AllocationItem> items;

  /// Import the files with their own tags and no review. False is the same
  /// request as absent, so it is left out.
  final bool autoImport;

  /// Import also a file the library already has, as a second track; only
  /// with [autoImport]. Left out when false, as [autoImport] is.
  final bool importDuplicates;

  Map<String, dynamic> toJson() => {
    'batch_uuid': batchUuid,
    if (label != null) 'label': label,
    if (autoImport) 'auto_import': true,
    if (importDuplicates) 'import_duplicates': true,
    'items': [
      for (final i in items)
        {
          'item_uuid': i.itemUuid,
          'filename': i.filename,
          'byte_length': i.byteLength,
          'sha256': i.sha256,
        },
    ],
  };

  /// The body frozen by `DurableSubmission.prepare`: `jsonEncode` of
  /// [toJson], stable for the same request.
  String toFrozenJson() => jsonEncode(toJson());

  /// The [importDuplicates] of a body [toFrozenJson] made.
  static bool frozenImportsDuplicates(String frozenJson) =>
      (jsonDecode(frozenJson) as Map)['import_duplicates'] == true;
}

/// A duplicate-check layer.
enum DuplicateLayer { exact, fingerprint }

/// How much of the owner's library one layer could compare
/// (`LayerCoverage`). Every field null = unknown.
class LayerCoverage {
  const LayerCoverage({
    this.subjectState,
    this.libraryPending,
    this.libraryFailed,
    this.libraryNotComparable,
  });
  final String? subjectState;
  final int? libraryPending;
  final int? libraryFailed;
  final int? libraryNotComparable;

  /// Unknown (all null) when the layer is missing or not an object; a count
  /// that is missing or not an int is unknown, never 0.
  factory LayerCoverage.fromJson(Object? json) {
    if (json is! Map) return const LayerCoverage();
    final m = Map<String, dynamic>.from(json);
    final state = m['subject_state'];
    return LayerCoverage(
      subjectState: state is String ? state : null,
      libraryPending: jsonCountOrNull(m, 'library_pending'),
      libraryFailed: jsonCountOrNull(m, 'library_failed'),
      libraryNotComparable: jsonCountOrNull(m, 'library_not_comparable'),
    );
  }

  /// The subject is `current` and nothing in the library is pending or
  /// failed (both known zero). Not-comparable tracks don't block it.
  bool get isComplete =>
      subjectState == 'current' && libraryPending == 0 && libraryFailed == 0;
}

/// Who a match points at.
sealed class DuplicateSubject {
  const DuplicateSubject();
}

/// A library track, with its summary resolved when the server read the item
/// ([available] false: the track is gone; the summary is then absent).
final class LibraryTrackSubject extends DuplicateSubject {
  const LibraryTrackSubject({
    required this.trackUuid,
    this.available,
    this.title,
    this.artist,
    this.album,
    this.codec,
    this.bitrateKbps,
    this.durationS,
  });
  final String trackUuid;
  final bool? available;
  final String? title;
  final String? artist;
  final String? album;
  final String? codec;
  final double? bitrateKbps;
  final double? durationS;
}

/// Another staged upload item of the same user.
final class StagedItemSubject extends DuplicateSubject {
  const StagedItemSubject({
    required this.itemUuid,
    this.available,
    this.filename,
    this.batchUuid,
    this.batchCreatedAt,
  });
  final String itemUuid;
  final bool? available;
  final String? filename;
  final String? batchUuid;

  /// Unix seconds.
  final int? batchCreatedAt;
}

/// A subject kind this client doesn't know; kept so a match is never lost.
final class UnknownDuplicateSubject extends DuplicateSubject {
  const UnknownDuplicateSubject();
}

/// One match (`{subject_kind, track_uuid?, item_uuid?, kind, band, score?,
/// available, track?, staged_item?}`).
class DuplicateMatch {
  const DuplicateMatch({
    required this.kind,
    required this.band,
    required this.score,
    required this.subject,
  });

  /// A [FormatException] when the match is malformed.
  factory DuplicateMatch.fromJson(Object? json) {
    final m = jsonObject(json, 'match');
    final subjectKind = jsonString(m, 'subject_kind');
    final kind = jsonString(m, 'kind');
    final band = jsonString(m, 'band');
    final score = jsonDoubleOrNull(m, 'score');
    final DuplicateSubject subject;
    switch (subjectKind) {
      case 'library_track':
        final trackJson = m['track'];
        final track = trackJson == null ? null : jsonObject(trackJson, 'track');
        subject = LibraryTrackSubject(
          trackUuid: jsonString(m, 'track_uuid'),
          available: jsonBoolOrNull(m, 'available'),
          title: track == null ? null : jsonStringOrNull(track, 'title'),
          artist: track == null ? null : jsonStringOrNull(track, 'artist'),
          album: track == null ? null : jsonStringOrNull(track, 'album'),
          codec: track == null ? null : jsonStringOrNull(track, 'codec'),
          bitrateKbps: track == null
              ? null
              : jsonDoubleOrNull(track, 'bitrate_kbps'),
          durationS: track == null
              ? null
              : jsonDoubleOrNull(track, 'duration_s'),
        );
      case 'staged_item':
        final stagedJson = m['staged_item'];
        final staged = stagedJson == null
            ? null
            : jsonObject(stagedJson, 'staged_item');
        subject = StagedItemSubject(
          itemUuid: jsonString(m, 'item_uuid'),
          available: jsonBoolOrNull(m, 'available'),
          filename: staged == null
              ? null
              : jsonStringOrNull(staged, 'filename'),
          batchUuid: staged == null
              ? null
              : jsonStringOrNull(staged, 'batch_uuid'),
          batchCreatedAt: staged == null
              ? null
              : jsonIntOrNull(staged, 'batch_created_at'),
        );
      default:
        subject = const UnknownDuplicateSubject();
    }
    return DuplicateMatch(
      kind: kind,
      band: band,
      score: score,
      subject: subject,
    );
  }

  /// `exact` or `fingerprint` (raw).
  final String kind;

  /// `exact`, `strong` or `possible` (raw).
  final String band;

  /// Null for exact matches.
  final double? score;
  final DuplicateSubject subject;

  bool get isExact => kind == 'exact';
}

/// An item's `duplicate_check` (`DuplicateReport`). The match list is
/// complete (uncapped). A check that can't be read ([isReadable] false) is
/// never "none found" and never makes the item unreadable.
class DuplicateCheck {
  const DuplicateCheck({
    required this.status,
    required this.exact,
    required this.fingerprint,
    required this.matches,
    this.isReadable = true,
  });

  /// Never throws: malformed input is an unreadable check.
  factory DuplicateCheck.fromJson(Object? json) {
    try {
      final m = jsonObject(json, 'duplicate check');
      final status = m['status'];
      return DuplicateCheck(
        status: status is String ? status : null,
        exact: LayerCoverage.fromJson(m['exact']),
        fingerprint: LayerCoverage.fromJson(m['fingerprint']),
        matches: [
          for (final x in jsonList(m, 'matches')) DuplicateMatch.fromJson(x),
        ],
      );
    } on FormatException {
      return const DuplicateCheck.unreadable();
    }
  }

  const DuplicateCheck.unreadable()
    : status = null,
      exact = const LayerCoverage(),
      fingerprint = const LayerCoverage(),
      matches = const [],
      isReadable = false;

  /// `complete` or `failed` (raw; anything else is not "complete").
  final String? status;

  final LayerCoverage exact;
  final LayerCoverage fingerprint;
  final List<DuplicateMatch> matches;
  final bool isReadable;

  /// The check was read and ran to completion (`status` is `complete`). An
  /// unreadable or failed check is never "no duplicates found".
  bool get ranToCompletion => isReadable && status == 'complete';

  /// The rule: "no duplicates found" may be said for [layers] only
  /// for a readable, complete check with no matches and every named layer
  /// complete.
  bool noDuplicatesFound({required Set<DuplicateLayer> layers}) {
    if (layers.isEmpty) {
      throw ArgumentError.value(layers, 'layers', 'must name a layer');
    }
    if (!ranToCompletion || matches.isNotEmpty) return false;
    return layers.every(
      (l) => (l == DuplicateLayer.exact ? exact : fingerprint).isComplete,
    );
  }
}

/// The tags read from the file (detected metadata v1). Every tag may be
/// null (unknown).
class DetectedTags {
  const DetectedTags({
    this.title,
    this.artist,
    this.album,
    this.albumArtist,
    this.date,
    this.year,
    this.genre,
    this.trackNumber,
    this.discNumber,
  });

  /// An absent or null `tags` object is all-null tags.
  factory DetectedTags.fromJson(Object? json) {
    if (json == null) return const DetectedTags();
    final m = jsonObject(json, 'tags');
    return DetectedTags(
      title: jsonStringOrNull(m, 'title'),
      artist: jsonStringOrNull(m, 'artist'),
      album: jsonStringOrNull(m, 'album'),
      albumArtist: jsonStringOrNull(m, 'album_artist'),
      date: jsonStringOrNull(m, 'date'),
      year: jsonIntOrNull(m, 'year'),
      genre: jsonStringOrNull(m, 'genre'),
      trackNumber: jsonIntOrNull(m, 'track_number'),
      discNumber: jsonIntOrNull(m, 'disc_number'),
    );
  }

  final String? title;
  final String? artist;
  final String? album;
  final String? albumArtist;
  final String? date;
  final int? year;
  final String? genre;
  final int? trackNumber;
  final int? discNumber;

  /// The value of an editable field key (`title`, `artist`, `album`,
  /// `album_artist`, `date`, `year`, `genre`, `track_number`,
  /// `disc_number`); null for any other key.
  Object? valueOf(String key) => switch (key) {
    'title' => title,
    'artist' => artist,
    'album' => album,
    'album_artist' => albumArtist,
    'date' => date,
    'year' => year,
    'genre' => genre,
    'track_number' => trackNumber,
    'disc_number' => discNumber,
    _ => null,
  };
}

/// An item's `detected_metadata` (v1). Audio facts null = unknown, never 0.
class DetectedMetadata {
  const DetectedMetadata({
    this.codec,
    this.durationS,
    this.bitrateKbps,
    this.tags = const DetectedTags(),
  });

  factory DetectedMetadata.fromJson(Object? json) {
    final m = jsonObject(json, 'detected metadata');
    return DetectedMetadata(
      codec: jsonStringOrNull(m, 'codec'),
      durationS: jsonDoubleOrNull(m, 'duration_s'),
      bitrateKbps: jsonDoubleOrNull(m, 'bitrate_kbps'),
      tags: DetectedTags.fromJson(m['tags']),
    );
  }

  final String? codec;
  final double? durationS;
  final double? bitrateKbps;
  final DetectedTags tags;
}

/// The duplicates the user chose to import anyway
/// (`acknowledged_duplicates`).
class AcknowledgedDuplicates {
  const AcknowledgedDuplicates({
    this.libraryTracks = const {},
    this.stagedItems = const {},
  });
  static const none = AcknowledgedDuplicates();
  final Set<String> libraryTracks;
  final Set<String> stagedItems;
  bool get isEmpty => libraryTracks.isEmpty && stagedItems.isEmpty;

  /// Sorted lists, so the same set always encodes to the same text.
  Map<String, dynamic> toJson() => {
    'library_tracks': libraryTracks.toList()..sort(),
    'staged_items': stagedItems.toList()..sort(),
  };
}

/// `POST .../commit` body, without the operation id (added by the durable
/// submission layer). Canonical: edit keys are sorted and the ack sets are
/// sorted, so the same request always freezes to the same text.
class CommitBody {
  const CommitBody({
    required this.baseReviewVersion,
    required this.edits,
    required this.writeTags,
    required this.acknowledged,
    this.useFileTags = false,
  });
  final int baseReviewVersion;

  /// Field key to new value; an explicit null (clear the field) is kept.
  final Map<String, Object?> edits;
  final bool writeTags;
  final AcknowledgedDuplicates acknowledged;

  /// Import the file's own tags, not those typed for an earlier, failed try.
  final bool useFileTags;

  Map<String, dynamic> toJson() {
    final keys = edits.keys.toList()..sort();
    return {
      'base_review_version': baseReviewVersion,
      'edits': {for (final k in keys) k: edits[k]},
      'write_tags': writeTags,
      'acknowledged_duplicates': acknowledged.toJson(),
      if (useFileTags) 'use_file_tags': true,
    };
  }
}

/// `POST .../resolve-duplicate` body, without the operation id.
class ResolveDuplicateBody {
  const ResolveDuplicateBody({
    required this.expectedReviewVersion,
    required this.existingTrackUuid,
  });
  final int expectedReviewVersion;
  final String existingTrackUuid;
  Map<String, dynamic> toJson() => {
    'expected_review_version': expectedReviewVersion,
    'existing_track_uuid': existingTrackUuid,
  };
}

/// `GET /tracks/uploads/usage`: the caller's storage use against the limit.
/// Every count is null when the server did not give a usable one (unknown,
/// never 0). [queuedBytes] is the expected bytes of the files announced and
/// not yet sent.
class UploadUsage {
  const UploadUsage({
    this.libraryBytes,
    this.librarySizesUnknown,
    this.waitingBytes,
    this.waitingToCheck,
    required this.limit,
    this.backgroundPaused,
    this.queuedBytes,
  });

  factory UploadUsage.fromJson(Map<Object?, Object?> json) {
    final paused = json['background_paused'];
    return UploadUsage(
      libraryBytes: jsonCountOrNull(json, 'library_bytes'),
      librarySizesUnknown: jsonCountOrNull(json, 'library_sizes_unknown'),
      waitingBytes: jsonCountOrNull(json, 'waiting_bytes'),
      waitingToCheck: jsonCountOrNull(json, 'waiting_to_check'),
      limit: SizeLimit.read(json, 'limit_bytes'),
      backgroundPaused: paused is bool ? paused : null,
      queuedBytes: jsonCountOrNull(json, 'queued_bytes'),
    );
  }

  final int? queuedBytes;
  final int? libraryBytes;
  final int? librarySizesUnknown;
  final int? waitingBytes;
  final int? waitingToCheck;
  final SizeLimit limit;
  final bool? backgroundPaused;
}
