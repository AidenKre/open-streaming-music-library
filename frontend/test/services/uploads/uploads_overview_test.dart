// What the Uploads page shows per item (bytes, progress, status, error),
// the overall counts, and which actions each item offers in each state,
// online and not (these rules are model rules, the page only renders them).
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' show AppDatabase;
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart'
    show UploadsOverviewWithRows, overviewOfIntents;

const _mb = 1024 * 1024;

UploadIntentRecord _intent(
  String uuid,
  String state, {
  String? code,
  int? length = 10 * _mb,
  String name = 'song.flac',
  String batch = 'b-1',
  String? sha256,
  bool? retryable,
  String? runId,
}) => intentRecord(
  uuid,
  batchUuid: batch,
  displayName: name,
  state: state,
  lastErrorCode: code,
  localBindingId: 'bind-1',
  expectedLength: length,
  expectedSha256: sha256,
  lastErrorRetryable: retryable,
  runId: runId,
);

UploadRun _run(
  String id, {
  int? filesFound,
  int? bytesFound,
  int? filesPrepared,
  int? alreadyOnServer,
  int? leftOut,
  int? notSentLimit,
  String state = 'sending',
  String kind = 'files',
  int createdAt = 1,
}) => UploadRun(
  runId: id,
  localBindingId: 'bind-1',
  kind: kind,
  label: 'Run $id',
  rootPath: null,
  autoImport: false,
  state: state,
  filesFound: filesFound,
  bytesFound: bytesFound,
  filesPrepared: filesPrepared,
  alreadyOnServer: alreadyOnServer,
  leftOut: leftOut,
  notSentLimit: notSentLimit,
  createdAt: createdAt,
  updatedAt: 1,
);

UploadRow _row(
  String state, {
  String? code,
  UploadsAvailability availability = UploadsAvailability.available,
  Set<String> otherDeviceSending = const {},
  String? sha256,
}) => overviewOfIntents(
  intents: [_intent('i', state, code: code, sha256: sha256)],
  progress: const {},
  availability: availability,
  otherDeviceSending: otherDeviceSending,
).rows.single;

const _allStates = [
  'allocating',
  'allocated',
  'transferring',
  'receiving',
  'validating',
  'review_ready',
  'committing',
  'imported',
  'duplicate',
  'expanded',
  'failed',
  'duplicate_conflict',
  'expired',
  'cancelled',
  'cancelling',
  'source_changed',
  'needs_reselect',
  'rejected',
  'on_other_device',
  'review_submitted',
  'teleporting',
];

void main() {
  group('availability', () {
    const block = UploadsFeature(version: 1);
    test('a live block online is available', () {
      expect(
        uploadsAvailability(
          offline: false,
          blocked: ServerBlockedReason.none,
          feature: const AdvertisedFeature(block, fromCache: false),
        ),
        UploadsAvailability.available,
      );
    });
    test('a cached block or a block still loading is not network-usable', () {
      expect(
        uploadsAvailability(
          offline: false,
          blocked: ServerBlockedReason.none,
          feature: const AdvertisedFeature(block, fromCache: true),
        ),
        UploadsAvailability.cachedOnly,
      );
      expect(
        uploadsAvailability(
          offline: false,
          blocked: ServerBlockedReason.none,
          feature: null,
          featureLoading: true,
        ),
        UploadsAvailability.cachedOnly,
      );
    });
    test('no block: not advertised', () {
      expect(
        uploadsAvailability(
          offline: false,
          blocked: ServerBlockedReason.none,
          feature: null,
        ),
        UploadsAvailability.notAdvertised,
      );
    });
    test('offline wins over the block; blocked wins over offline', () {
      expect(
        uploadsAvailability(
          offline: true,
          blocked: ServerBlockedReason.none,
          feature: const AdvertisedFeature(block, fromCache: true),
        ),
        UploadsAvailability.offline,
      );
      for (final reason in [
        ServerBlockedReason.differentServer,
        ServerBlockedReason.signedOut,
      ]) {
        expect(
          uploadsAvailability(
            offline: true,
            blocked: reason,
            feature: const AdvertisedFeature(block, fromCache: false),
          ),
          UploadsAvailability.serverBlocked,
        );
      }
    });
  });

  group('actions per state, online', () {
    test('cancel: every unfinished item the server can still cancel', () {
      const cancellable = {
        'allocating',
        'allocated',
        'transferring',
        'receiving',
        'validating',
        'review_ready',
        'failed',
        'duplicate_conflict',
        'source_changed',
        'needs_reselect',
        'rejected',
        'on_other_device',
      };
      for (final s in _allStates) {
        expect(_row(s).canCancel, cancellable.contains(s), reason: s);
      }
    });
    test('reselect only when the source was lost or changed', () {
      for (final s in _allStates) {
        expect(
          _row(s).canReselect,
          s == 'needs_reselect' || s == 'source_changed',
          reason: s,
        );
      }
    });
    // A duplicate_conflict item needs a decision in the review
    // (Use existing track / Back to review), also after leaving the page.
    test('Review tags for ready items and items that need a duplicate '
        'decision', () {
      for (final s in _allStates) {
        expect(
          _row(s).canReviewTags,
          s == 'review_ready' || s == 'duplicate_conflict',
          reason: s,
        );
      }
    });
    test('an unpacked ZIP lists its files', () {
      for (final s in _allStates) {
        expect(_row(s).canOpenChildren, s == 'expanded', reason: s);
      }
    });
    test('needs attention: failed, refused, or waiting for the user', () {
      const attention = {
        'failed',
        'rejected',
        'needs_reselect',
        'source_changed',
        'duplicate_conflict',
        'on_other_device',
      };
      for (final s in _allStates) {
        expect(_row(s).needsAttention, attention.contains(s), reason: s);
      }
      expect(
        _row('allocated', code: 'upload_slots_busy').needsAttention,
        isFalse,
      );
    });
  });

  // An adopted item whose bytes the server still needs can only come from
  // the device that picked it; this device offers Cancel only. The app
  // checks whether another device is sending the upload (UploadArrivals)
  // instead of hedging.
  group('another device is sending the upload', () {
    const sendingText = 'Another device is sending this upload.';
    const sendingStatus = 'Uploading from another device';

    test('a waiting row of an upload being sent: says so, Cancel stays, '
        'nothing about adding it again, no attention needed', () {
      final row = _row('on_other_device', otherDeviceSending: {'b-1'});
      // The row itself is not arriving: it still waits.
      expect(row.statusText, 'Waiting for the file');
      expect(row.detailText, sendingText);
      expect(row.offersCancel, isTrue);
      expect(row.canCancel, isTrue);
      expect(row.offersRetry, isFalse);
      expect(row.offersReselect, isFalse);
      expect(row.needsAttention, isFalse);
    });

    test('the attention count agrees with the rows', () {
      final o = overviewOfIntents(
        intents: [
          _intent('a', 'on_other_device'),
          _intent('b', 'on_other_device', batch: 'b-2'),
        ],
        progress: const {},
        availability: UploadsAvailability.available,
        otherDeviceSending: {'b-1'},
      );
      expect(o.counts.needsAttention, 1);
    });

    test('another upload being sent changes nothing here', () {
      final row = _row('on_other_device', otherDeviceSending: {'b-2'});
      expect(row.statusText, 'Waiting for the file');
      expect(row.needsAttention, isTrue);
    });

    test('a row this device did not pick that the server is receiving: '
        'another device is sending it, whatever was seen before', () {
      final row = _row('receiving');
      expect(row.statusText, sendingStatus);
      expect(row.detailText, sendingText);
      expect(row.offersCancel, isTrue);
      expect(row.needsAttention, isFalse);
    });

    test("this device's own transfer is unchanged", () {
      final row = _row('receiving', sha256: 'abc', otherDeviceSending: {'b-1'});
      expect(row.statusText, 'Uploading');
      expect(row.detailText, isNull);
      final waiting = _row(
        'allocated',
        sha256: 'abc',
        otherDeviceSending: {'b-1'},
      );
      expect(waiting.statusText, 'Queued');
      expect(waiting.detailText, isNull);
    });
  });

  test('an item waiting for its file from another device: plain words, '
      'Cancel only, needs attention', () {
    final row = _row('on_other_device');
    expect(row.statusText, 'Waiting for the file');
    // Nothing of this upload is arriving (no other device sending it, or
    // this device added it and lost its record), so the true step, with no
    // hedge.
    expect(
      row.detailText,
      "This device cannot find this file, so it can't send it. Cancel it "
      'and add it again.',
    );
    expect(row.offersCancel, isTrue);
    expect(row.canCancel, isTrue);
    expect(row.offersReselect, isFalse);
    expect(row.offersRetry, isFalse);
    expect(row.offersReviewTags, isFalse);
    expect(row.offersChildren, isFalse);
    expect(row.sending, isFalse);
    expect(row.needsAttention, isTrue);
    expect(
      _row(
        'on_other_device',
        availability: UploadsAvailability.offline,
      ).canCancel,
      isTrue,
    );
  });

  test('what a state offers does not depend on the network (shown disabled '
      'with an explanation, never hidden)', () {
    for (final a in UploadsAvailability.values) {
      for (final s in _allStates) {
        final online = _row(s);
        final row = _row(s, availability: a);
        expect(row.offersCancel, online.canCancel, reason: '$a $s');
        expect(row.offersReselect, online.canReselect, reason: '$a $s');
        expect(row.offersReviewTags, online.canReviewTags, reason: '$a $s');
        expect(row.offersChildren, online.canOpenChildren, reason: '$a $s');
      }
    }
  });

  test('without network every network action is off, in every state', () {
    for (final a in [
      UploadsAvailability.offline,
      UploadsAvailability.serverBlocked,
      UploadsAvailability.cachedOnly,
      UploadsAvailability.notAdvertised,
    ]) {
      for (final s in _allStates) {
        final row = _row(s, availability: a);
        expect(
          [row.canReselect, row.canReviewTags, row.canOpenChildren],
          everyElement(isFalse),
          reason: '$a $s',
        );
        // A cancel is written here first and sent when the server is back.
        expect(row.canCancel, row.offersCancel, reason: '$a $s');
        // The cached status is still shown.
        expect(row.statusText, isNotEmpty);
      }
      final overview = UploadsOverview.of(availability: a);
      expect(overview.canAddFiles, isFalse);
      expect(overview.unavailableText, isNotNull);
    }
  });

  test('the explanation for disabled actions', () {
    String? text(UploadsAvailability a) =>
        UploadsOverview.of(availability: a).unavailableText;
    expect(text(UploadsAvailability.available), isNull);
    expect(text(UploadsAvailability.offline), 'Unavailable while offline');
    expect(
      text(UploadsAvailability.serverBlocked),
      'Unavailable while network features are paused',
    );
    expect(
      text(UploadsAvailability.cachedOnly),
      'Waiting for the server to answer',
    );
    expect(
      text(UploadsAvailability.notAdvertised),
      "This server doesn't offer uploads",
    );
  });

  group('rows', () {
    test('status and detail come from the one text function', () {
      final busy = _row('allocated', code: 'upload_slots_busy');
      expect(busy.statusText, 'Waiting for the server');
      final failed = overviewOfIntents(
        intents: [_intent('i', 'failed', code: 'upload_write_failed')],
        progress: const {},
        availability: UploadsAvailability.available,
      ).rows.single;
      expect(failed.statusText, 'Failed');
      expect(failed.detailText, 'The server could not store the file.');
    });

    test('a failed item over the storage limit reads the archive sentence for '
        'a .zip and the file sentence for any other name', () {
      String detail(String name) => overviewOfIntents(
        intents: [
          _intent('i', 'failed', code: 'storage_limit_exceeded', name: name),
        ],
        progress: const {},
        availability: UploadsAvailability.available,
      ).rows.single.detailText!;
      expect(detail('Album.ZIP'), storageLimitArchiveText);
      expect(detail('Song.flac'), storageLimitFileText);
    });

    test('a sending item shows bytes sent of the total and a fraction', () {
      final row = overviewOfIntents(
        intents: [_intent('i', 'transferring')],
        progress: const {'i': 3 * _mb},
        availability: UploadsAvailability.available,
      ).rows.single;
      expect(row.sending, isTrue);
      expect(row.sentBytes, 3 * _mb);
      expect(row.totalBytes, 10 * _mb);
      expect(row.fraction, closeTo(0.3, 1e-9));
      expect(row.sizeText, '3.0 MB of 10.0 MB');
    });

    test('a sending item with no progress yet: sent is unknown, not 0', () {
      final row = _row('transferring');
      expect(row.sending, isTrue);
      expect(row.sentBytes, isNull);
      expect(row.fraction, isNull);
      expect(row.sizeText, '10.0 MB');
    });

    test('an unknown total: no fraction, no invented size', () {
      final sending = overviewOfIntents(
        intents: [_intent('i', 'transferring', length: null)],
        progress: const {'i': 3 * _mb},
        availability: UploadsAvailability.available,
      ).rows.single;
      expect(sending.totalBytes, isNull);
      expect(sending.fraction, isNull);
      expect(sending.sizeText, '3.0 MB sent');
      final idle = overviewOfIntents(
        intents: [_intent('i', 'validating', length: null)],
        progress: const {},
        availability: UploadsAvailability.available,
      ).rows.single;
      expect(idle.sizeText, isNull);
    });

    test('items not sending show their size and no progress', () {
      for (final s in ['allocated', 'validating', 'review_ready', 'failed']) {
        final row = overviewOfIntents(
          intents: [_intent('i', s)],
          // A stale progress entry for an item no longer sending is ignored.
          progress: const {'i': 5 * _mb},
          availability: UploadsAvailability.available,
        ).rows.single;
        expect(row.sending, isFalse, reason: s);
        expect(row.sentBytes, isNull, reason: s);
        expect(row.sizeText, '10.0 MB', reason: s);
      }
      expect(_row('receiving').sending, isTrue);
    });

    test('rows keep the intents order and identity', () {
      final overview = overviewOfIntents(
        intents: [
          _intent('a', 'allocated', name: 'one.flac', batch: 'b-1'),
          _intent('b', 'review_ready', name: 'two.mp3', batch: 'b-2'),
        ],
        progress: const {},
        availability: UploadsAvailability.available,
      );
      expect([for (final r in overview.rows) r.itemUuid], ['a', 'b']);
      expect(
        [for (final r in overview.rows) r.displayName],
        ['one.flac', 'two.mp3'],
      );
      expect(overview.rows.last.batchUuid, 'b-2');
    });
  });

  group('counts', () {
    test('every item lands in its group; total counts everything', () {
      final overview = overviewOfIntents(
        intents: [for (final (i, s) in _allStates.indexed) _intent('i$i', s)],
        progress: const {},
        availability: UploadsAvailability.available,
      );
      final c = overview.counts;
      expect(c.total, _allStates.length);
      // allocating allocated transferring receiving validating committing
      // review_submitted
      expect(c.inProgress, 7);
      expect(c.readyForReview, 1);
      // failed duplicate_conflict source_changed needs_reselect rejected
      // on_other_device
      expect(c.needsAttention, 6);
      // imported duplicate expanded
      expect(c.done, 3);
      // cancelled cancelling
      expect(c.cancelled, 2);
      expect(c.expired, 1);
    });

    test('summary text leaves out empty groups', () {
      const c = UploadCounts(
        total: 5,
        inProgress: 2,
        readyForReview: 0,
        needsAttention: 1,
        done: 2,
        cancelled: 0,
        expired: 0,
      );
      expect(
        c.summaryText,
        '5 files · 2 in progress · 1 needs attention · 2 done',
      );
      const one = UploadCounts(
        total: 1,
        inProgress: 0,
        readyForReview: 1,
        needsAttention: 0,
        done: 0,
        cancelled: 0,
        expired: 0,
      );
      expect(one.summaryText, '1 file · 1 ready for review');
      const closed = UploadCounts(
        total: 3,
        inProgress: 0,
        readyForReview: 0,
        needsAttention: 2,
        done: 0,
        cancelled: 2,
        expired: 1,
      );
      expect(
        closed.summaryText,
        '3 files · 2 need attention · 2 cancelled · 1 expired',
      );
    });

    test('the header summary has the thousands separator', () {
      const big = UploadCounts(
        total: 50000,
        inProgress: 49800,
        readyForReview: 1200,
        needsAttention: 1000,
        done: 2000,
        cancelled: 1500,
        expired: 1100,
      );
      expect(
        big.summaryText,
        '50,000 files · 49,800 in progress · 1,200 ready for review · '
        '1,000 need attention · 2,000 done · 1,500 cancelled · 1,100 expired',
      );
    });
  });

  group('counts from the run aggregates', () {
    test('the groups add up over the runs, from the grouped counts and not '
        'from the intents', () {
      final overview = UploadsOverview.of(
        availability: UploadsAvailability.available,
        topLevelCounts: {
          'imported': 3,
          'review_ready': 1,
          'failed': 1,
          'allocated': 2,
          'cancelled': 1,
          'expired': 4,
        },
        runCounts: {
          'r1': {'imported': 3, 'review_ready': 1, 'failed': 1},
          'r2': {'allocated': 2, 'cancelled': 1, 'expired': 4},
        },
        runs: [_run('r1'), _run('r2')],
      );
      final c = overview.counts;
      expect(c.total, 12);
      expect(c.inProgress, 2);
      expect(c.readyForReview, 1);
      expect(c.needsAttention, 1);
      expect(c.done, 3);
      expect(c.cancelled, 1);
      expect(c.expired, 4);
      expect(overview.runs.first.rows, 5);
      expect(overview.runs.last.rows, 7);
    });

    test(
      'a run listed as waiting for the server says so; the others do not',
      () {
        final overview = UploadsOverview.of(
          availability: UploadsAvailability.available,
          runs: [
            _run('r1', state: 'preparing'),
            _run('r2', state: 'preparing'),
          ],
          runsWaitingForServer: {'r1'},
        );
        final byId = {for (final r in overview.runs) r.runId: r};
        expect(byId['r1']!.waitingForServer, isTrue);
        expect(byId['r2']!.waitingForServer, isFalse);
      },
    );

    test('the flag also reaches a run summary that has its tally reads', () {
      final overview = UploadsOverview.of(
        availability: UploadsAvailability.available,
        runs: [
          _run('r1', state: 'preparing'),
          _run('r2', state: 'preparing'),
        ],
        runsWaitingForServer: {'r1'},
        tallyReads: UploadTallyReads(
          batchRuns: const {},
          unsentBatchRuns: const {},
          selfCancelled: const {},
          batchesRead: const {},
        ),
      );
      final byId = {for (final r in overview.runs) r.runId: r};
      expect(byId['r1']!.waitingForServer, isTrue);
      expect(byId['r2']!.waitingForServer, isFalse);
    });

    test("the newest run's line comes first, equal times by run id", () {
      final overview = UploadsOverview.of(
        availability: UploadsAvailability.available,
        runs: [
          _run('r1', createdAt: 1),
          _run('r3', createdAt: 2),
          _run('r2', createdAt: 2),
        ],
      );
      expect(overview.runs.map((r) => r.runId), ['r2', 'r3', 'r1']);
    });

    test('an item with no run (adopted from the server) is still counted', () {
      final overview = UploadsOverview.of(
        availability: UploadsAvailability.available,
        topLevelCounts: {'imported': 1, 'failed': 1},
        runCounts: {
          'r1': {'imported': 1},
        },
        runs: [_run('r1')],
      );
      expect(overview.counts.total, 2);
      expect(overview.counts.needsAttention, 1);
    });

    test('a run whose files found is unknown shows no count, never 0', () {
      final overview = UploadsOverview.of(
        availability: UploadsAvailability.available,
        runCounts: {
          'r1': {'allocated': 2},
          'r2': {'allocated': 1},
        },
        runs: [
          _run('r1'),
          _run('r2', filesFound: 0, bytesFound: 0, leftOut: 0),
        ],
      );
      final unknown = overview.runs.first;
      expect(unknown.filesFound, isNull);
      expect(unknown.bytesFound, isNull);
      expect(unknown.filesPrepared, isNull);
      expect(unknown.alreadyOnServer, isNull);
      expect(unknown.leftOut, isNull);
      expect(unknown.notSentLimit, isNull);
      final known = overview.runs.last;
      expect(known.filesFound, 0);
      expect(known.leftOut, 0);
      expect(known.notSentLimit, isNull);
    });
  });

  group('a cancelled run with files it never held', () {
    test('says how many files were not added, whatever ended it', () {
      final s = UploadRunSummary(
        _run('r1', filesFound: 500, state: 'cancelled'),
        {'imported': 150, 'cancelled': 50},
      );
      expect(s.notAddedLine, '300 files were not added.');
      final one = UploadRunSummary(
        _run('r2', filesFound: 3, state: 'cancelled'),
        {'imported': 2},
      );
      expect(one.notAddedLine, '1 file was not added.');
      final many = UploadRunSummary(
        _run('r3', filesFound: 5000, state: 'cancelled'),
        {'imported': 1},
      );
      expect(many.notAddedLine, '4,999 files were not added.');
    });

    test('files left out or already on the server are not counted again', () {
      final s = UploadRunSummary(
        _run(
          'r1',
          filesFound: 500,
          filesPrepared: 500,
          leftOut: 20,
          alreadyOnServer: 30,
          state: 'cancelled',
        ),
        {'imported': 450},
      );
      expect(s.notAddedLine, isNull);
    });

    test('counts only the files never prepared', () {
      final s = UploadRunSummary(
        _run('r1', filesFound: 500, filesPrepared: 340, state: 'cancelled'),
        {'imported': 340},
      );
      expect(s.notAddedLine, '160 files were not added.');
    });

    test('holds the files it has a row, a left-out or a known count for', () {
      final s = UploadRunSummary(
        _run('r1', filesFound: 400, leftOut: 3, alreadyOnServer: 2),
        {'imported': 20, 'allocated': 130},
      );
      expect(s.heldFiles, 155);
    });

    test('says nothing more when the files found are unknown, all held, or '
        'the run is still preparing', () {
      expect(
        UploadRunSummary(_run('r1', state: 'cancelled'), {
          'imported': 2,
        }).notAddedLine,
        isNull,
      );
      expect(
        UploadRunSummary(_run('r1', filesFound: 2, state: 'cancelled'), {
          'imported': 2,
        }).notAddedLine,
        isNull,
      );
      expect(
        UploadRunSummary(_run('r1', filesFound: 9), {
          'imported': 2,
        }).notAddedLine,
        '7 files were not added.',
      );
      expect(
        UploadRunSummary(_run('r1', filesFound: 9, state: 'preparing'), {
          'imported': 2,
        }).notAddedLine,
        isNull,
      );
    });

    test('a files run a restart cut says how many files were not added, '
        'while sending and once done', () {
      final sending = UploadRunSummary(
        _run('r1', filesFound: 5, filesPrepared: 2),
        {'allocated': 2},
      );
      expect(sending.notAddedLine, '3 files were not added.');
      expect(sending.offersCancel, isTrue);
      expect(
        UploadRunSummary(
          _run('r1', filesFound: 5, filesPrepared: 2, state: 'done'),
          {'imported': 2},
        ).notAddedLine,
        '3 files were not added.',
      );
      expect(
        UploadRunSummary(_run('r1', filesFound: 1001, filesPrepared: 1), {
          'allocated': 1,
        }).notAddedLine,
        '1,000 files were not added.',
      );
      expect(
        UploadRunSummary(
          _run('r1', filesFound: 5, filesPrepared: 2, kind: 'folder'),
          {'allocated': 2},
        ).notAddedLine,
        isNull,
      );
      expect(
        UploadRunSummary(
          _run('r1', filesFound: 5, filesPrepared: 2, state: 'preparing'),
          {'allocated': 2},
        ).notAddedLine,
        isNull,
      );
    });
  });

  group('a run waiting for its folder', () {
    const waiting = [
      'needs_reselect',
      'allocated',
      'transferring',
      'allocating',
    ];

    UploadsOverviewWithRows overviewOf(String runState) => overviewOfIntents(
      intents: [for (final s in waiting) _intent(s, s, runId: 'r1')],
      progress: const {},
      availability: UploadsAvailability.available,
      runCounts: {
        'r1': {for (final s in waiting) s: 1},
      },
      runs: [_run('r1', filesFound: 4, state: runState)],
    );

    test('its files that need bytes read "Waiting for the folder" and offer '
        'no Reselect, in the list and row by row', () {
      final overview = overviewOf('needs_folder');
      for (final row in overview.rows) {
        expect(row.statusText, 'Waiting for the folder', reason: row.itemUuid);
        expect(row.statusText, waitingForFolderText);
        expect(row.detailText, isNull, reason: row.itemUuid);
        expect(row.offersReselect, isFalse, reason: row.itemUuid);
      }
      for (final s in waiting) {
        final row = overview.rowFor(_intent(s, s, runId: 'r1'));
        expect(row.statusText, waitingForFolderText, reason: s);
        expect(row.detailText, isNull, reason: s);
        expect(row.offersReselect, isFalse, reason: s);
      }
    });

    test('the same files of a sending run read as today', () {
      final overview = overviewOf('sending');
      for (final s in waiting) {
        final today = _row(s);
        final row = overview.rows.firstWhere((r) => r.itemUuid == s);
        expect(row.statusText, today.statusText, reason: s);
        expect(row.detailText, today.detailText, reason: s);
        expect(row.offersReselect, today.offersReselect, reason: s);
        final byRow = overview.rowFor(_intent(s, s, runId: 'r1'));
        expect(byRow.statusText, today.statusText, reason: s);
        expect(byRow.offersReselect, today.offersReselect, reason: s);
      }
      expect(_row('needs_reselect').offersReselect, isTrue);
    });

    test('the header counts them as waiting for the folder, not in progress, '
        'as the page does', () {
      final waitingCounts = overviewOf('needs_folder').counts;
      expect(waitingCounts.waitingForFolder, 4);
      expect(waitingCounts.inProgress, 0);
      expect(waitingCounts.needsAttention, 0);
      expect(waitingCounts.summaryText, '4 files · 4 waiting for the folder');
      final sendingCounts = overviewOf('sending').counts;
      expect(sendingCounts.waitingForFolder, 0);
      expect(sendingCounts.inProgress, 3);
      expect(sendingCounts.needsAttention, 1);
    });

    test('waitingForBytes sums the four states that need bytes', () {
      final summary = UploadRunSummary(_run('r1', state: 'needs_folder'), {
        'allocating': 1,
        'needs_reselect': 2,
        'allocated': 3,
        'transferring': 4,
        'imported': 50,
        'receiving': 60,
      });
      expect(summary.waitingForBytes, 10);
      expect(UploadRunSummary(_run('r2'), const {}).waitingForBytes, 0);
    });
  });

  group('counts from the top-level aggregates', () {
    UploadsOverview overview(
      Map<String, int> topLevel, {
      Set<String> otherDeviceSending = const {},
      UploadsAvailability availability = UploadsAvailability.available,
    }) => UploadsOverview.of(
      availability: availability,
      topLevelCounts: topLevel,
      otherDeviceSending: otherDeviceSending,
    );

    test('one ZIP of 1,000 files reads one file: the files are counted under '
        'their archive, not in the header', () {
      final counts = overview({'expanded': 1}).counts;
      expect(counts.total, 1);
      expect(counts.done, 1);
      expect(counts.readyForReview, 0);
      expect(counts.summaryText, '1 file · 1 done');
    });

    test('a refused review needs attention and is not ready for review', () {
      final counts = overview({
        UploadIntentStore.refusedReviewGroup: 1,
        'review_ready': 2,
      }).counts;
      expect(counts.total, 3);
      expect(counts.readyForReview, 2);
      expect(counts.needsAttention, 1);
      expect(
        counts.summaryText,
        '3 files · 2 ready for review · 1 needs attention',
      );
    });

    test('an on_other_device row another device is sending does not need '
        'attention; one nobody is sending does', () {
      const sendingGroup = '${UploadIntentStore.otherDeviceGroupPrefix}b-1';
      const idleGroup = '${UploadIntentStore.otherDeviceGroupPrefix}b-2';
      final counts = overview(
        {sendingGroup: 3, idleGroup: 2},
        otherDeviceSending: {'b-1'},
      ).counts;
      expect(counts.total, 5);
      expect(counts.needsAttention, 2);
    });

    test('offline nothing is known to move, so an on_other_device row needs '
        'attention again', () {
      final counts = overview(
        {'${UploadIntentStore.otherDeviceGroupPrefix}b-1': 3},
        otherDeviceSending: {'b-1'},
        availability: UploadsAvailability.offline,
      ).counts;
      expect(counts.needsAttention, 3);
    });

    test('the groups read as the rows read: attention states, in progress, '
        'done, cancelled, expired', () {
      final counts = overview({
        'failed': 1,
        'rejected': 1,
        'on_other_device': 1,
        'allocated': 2,
        'imported': 3,
        'cancelled': 1,
        'expired': 4,
      }).counts;
      expect(counts.total, 13);
      expect(counts.needsAttention, 3);
      expect(counts.inProgress, 2);
      expect(counts.done, 3);
      expect(counts.cancelled, 1);
      expect(counts.expired, 4);
    });

    test('a file the person cancelled whose server was not told yet counts '
        'as cancelled, not in progress', () {
      final counts = overview({'allocating': 1, 'cancelling': 2}).counts;
      expect(counts.inProgress, 1);
      expect(counts.cancelled, 2);
      expect(counts.summaryText, '3 files · 1 in progress · 2 cancelled');
    });
  });

  test('the overview carries no limits line', () {
    final overview = UploadsOverview.of(
      availability: UploadsAvailability.available,
    );
    // ignore: avoid_dynamic_calls
    expect(() => (overview as dynamic).limitsText, throwsNoSuchMethodError);
  });

  // A stored `transferring` state without a network is not "Uploading":
  // nothing is moving.
  test('without network a transfer reads Paused, with no progress bar', () {
    for (final a in [
      UploadsAvailability.offline,
      UploadsAvailability.serverBlocked,
      UploadsAvailability.cachedOnly,
      UploadsAvailability.notAdvertised,
    ]) {
      for (final s in ['transferring', 'receiving']) {
        final row = overviewOfIntents(
          intents: [_intent('i', s)],
          progress: const {'i': 3 * _mb},
          availability: a,
        ).rows.single;
        expect(row.statusText, 'Paused', reason: '$a $s');
        expect(row.sending, isFalse, reason: '$a $s');
        expect(row.sentBytes, isNull, reason: '$a $s');
        expect(row.sizeText, '10.0 MB', reason: '$a $s');
      }
    }
    expect(_row('transferring').statusText, 'Uploading');
  });

  // Under a failed server check nothing can move either: a transfer reads
  // Paused (the offline row state), while the page's availability stays
  // what it is (no offline banner: the app is not offline).
  test('transfers paused (the server check failed): a transfer reads Paused, '
      'the availability is unchanged', () {
    for (final s in ['transferring', 'receiving']) {
      final overview = overviewOfIntents(
        intents: [_intent('i', s)],
        progress: const {'i': 3 * _mb},
        availability: UploadsAvailability.available,
        transfersPaused: true,
      );
      final row = overview.rows.single;
      expect(row.statusText, 'Paused', reason: s);
      expect(row.sending, isFalse, reason: s);
      expect(row.sentBytes, isNull, reason: s);
      expect(overview.availability, UploadsAvailability.available);
    }
  });

  // Cancel works while transfers are paused (the cancel is written here
  // first, the server is told when it is back); every other action still
  // needs the server.
  test('while transfers are paused Cancel is on wherever it is offered; '
      'Retry, Review tags, Reselect and the archive list stay off', () {
    for (final (a, paused) in [
      (UploadsAvailability.available, true),
      (UploadsAvailability.offline, false),
      (UploadsAvailability.offline, true),
    ]) {
      for (final s in _allStates) {
        final row = overviewOfIntents(
          intents: [_intent('i', s)],
          progress: const {},
          availability: a,
          transfersPaused: paused,
        ).rows.single;
        expect(row.canCancel, row.offersCancel, reason: '$a $paused $s');
        expect(
          [
            row.canRetry,
            row.canReviewTags,
            row.canReselect,
            row.canOpenChildren,
          ],
          everyElement(isFalse),
          reason: '$a $paused $s',
        );
      }
    }
    expect(_row('allocated').offersCancel, isTrue);
  });

  // Whether network actions are on is a model value the views read (the
  // file list's Try again), not a view rule.
  test('network actions are on only when uploads are available', () {
    for (final a in UploadsAvailability.values) {
      expect(
        UploadsOverview.of(availability: a).networkActionsEnabled,
        a == UploadsAvailability.available,
        reason: '$a',
      );
    }
  });

  // The server's per-item `retryable` flag decides whether a failed item
  // offers Retry; the code list is only the fallback while no flag is known
  // (before the first listing, offline).
  group('TR-UPLOAD-03 Retry follows the server retryable flag', () {
    // Picked on this device (it has the digest, so the bytes), unless
    // [picked] is false (adopted: no digest).
    UploadRow failed(String code, {bool? retryable, bool picked = true}) =>
        overviewOfIntents(
          intents: [
            _intent(
              'i',
              'failed',
              code: code,
              sha256: picked ? 'abc' : null,
              retryable: retryable,
            ),
          ],
          progress: const {},
          availability: UploadsAvailability.available,
        ).rows.single;

    test('retryable on the server: Retry, whatever the code', () {
      expect(
        failed('a_code_this_app_does_not_know', retryable: true).canRetry,
        isTrue,
      );
    });

    test('not retryable on the server: no Retry, even for a listed code', () {
      expect(failed('probe_timeout', retryable: false).offersRetry, isFalse);
    });

    test('no flag known: the code list, with the storage refusals of an '
        'archive', () {
      for (final code in [
        'probe_timeout',
        'probe_unavailable',
        'upload_source_missing',
        'upload_validation_failed',
        'insufficient_storage',
        'free_space_unknown',
        'upload_write_failed',
      ]) {
        expect(failed(code).offersRetry, isTrue, reason: code);
      }
      expect(failed('upload_invalid_audio').offersRetry, isFalse);
    });

    // The server lost the received file; its Retry puts the item back to
    // waiting for the bytes, which only a device that has them can send.
    // Retry here would strand it.
    group('the server lost the received file', () {
      test('picked on this device: Retry, and the text says to try again', () {
        final row = failed('upload_source_missing', retryable: true);
        expect(row.offersRetry, isTrue);
        expect(
          row.detailText,
          'The server no longer has the received file. Try again to send '
          'it.',
        );
      });

      test('not on this device: no Retry, Cancel, and the true step', () {
        final row = failed(
          'upload_source_missing',
          retryable: true,
          picked: false,
        );
        expect(row.offersRetry, isFalse);
        expect(row.canRetry, isFalse);
        expect(row.offersCancel, isTrue);
        // No "unless another device retries it": the device that added it
        // often can't (it lost its record, or its row never learns of the
        // failure).
        expect(
          row.detailText,
          'The server no longer has the received file, and this device '
          'cannot find it. Add the file again to upload it.',
        );
      });

      // The two rules agree: a lost file is failed, not waiting, so another
      // device sending other files of the upload changes nothing on it.
      test('while another device sends other files of the upload: still the '
          'lost-file text, Cancel, no Retry', () {
        final row = overviewOfIntents(
          intents: [
            _intent(
              'i',
              'failed',
              code: 'upload_source_missing',
              retryable: true,
            ),
            _intent('j', 'on_other_device'),
          ],
          progress: const {},
          availability: UploadsAvailability.available,
          otherDeviceSending: {'b-1'},
        ).rows.first;
        expect(row.statusText, 'Failed');
        expect(
          row.detailText,
          'The server no longer has the received file, and this device '
          'cannot find it. Add the file again to upload it.',
        );
        expect(row.offersRetry, isFalse);
        expect(row.offersCancel, isTrue);
        expect(row.needsAttention, isTrue);
      });

      test('not on this device, no flag known: no Retry either', () {
        expect(
          failed('upload_source_missing', picked: false).offersRetry,
          isFalse,
        );
      });

      test(
        'other retryable codes still offer Retry without the bytes here',
        () {
          expect(
            failed('probe_timeout', retryable: true, picked: false).offersRetry,
            isTrue,
          );
        },
      );
    });
  });

  group('the usage line', () {
    UploadUsage usage({
      int? libraryBytes = 190 * 1024 * 1024 * 1024,
      int? waitingBytes = 2 * 1024 * 1024 * 1024,
      int? librarySizesUnknown = 0,
      SizeLimit limit = const SizeLimitBytes(200 * 1024 * 1024 * 1024),
      int? queuedBytes,
    }) => UploadUsage(
      libraryBytes: libraryBytes,
      waitingBytes: waitingBytes,
      librarySizesUnknown: librarySizesUnknown,
      limit: limit,
      queuedBytes: queuedBytes,
    );
    final used = formatBytes(192 * 1024 * 1024 * 1024);
    final limitText = formatBytes(200 * 1024 * 1024 * 1024);

    test('a limit and every size known', () {
      expect(usageLineText(usage()), '$used of $limitText used');
    });

    test('a limit and some sizes unknown', () {
      expect(
        usageLineText(usage(librarySizesUnknown: 3)),
        'At least $used of $limitText used',
      );
    });

    test('no limit', () {
      expect(usageLineText(usage(limit: const SizeLimitNone())), '$used used');
    });

    test('no limit and some sizes unknown', () {
      expect(
        usageLineText(
          usage(limit: const SizeLimitNone(), librarySizesUnknown: 1),
        ),
        'At least $used used',
      );
    });

    group('the queued clause', () {
      const gb = 1024 * 1024 * 1024;
      UploadUsage queued({
        SizeLimit limit = const SizeLimitBytes(10 * gb),
        int librarySizesUnknown = 0,
        int? queuedBytes = 2 * gb,
      }) => usage(
        libraryBytes: 7 * gb,
        waitingBytes: 512 * 1024 * 1024,
        librarySizesUnknown: librarySizesUnknown,
        limit: limit,
        queuedBytes: queuedBytes,
      );

      test('with a limit', () {
        expect(
          usageLineText(queued()),
          '7.50 GB of 10.00 GB used, 2.00 GB queued to upload',
        );
      });

      test('with no limit', () {
        expect(
          usageLineText(queued(limit: const SizeLimitNone())),
          '7.50 GB used, 2.00 GB queued to upload',
        );
      });

      test('with some sizes unknown', () {
        expect(
          usageLineText(queued(librarySizesUnknown: 1)),
          'At least 7.50 GB of 10.00 GB used, 2.00 GB queued to upload',
        );
      });

      test('a queued figure of 0 or an unknown one adds nothing', () {
        expect(
          usageLineText(queued(queuedBytes: 0)),
          '7.50 GB of 10.00 GB used',
        );
        expect(
          usageLineText(queued(queuedBytes: null)),
          '7.50 GB of 10.00 GB used',
        );
      });

      test('an unknown limit stays null whatever is queued', () {
        expect(usageLineText(queued(limit: const SizeLimitUnknown())), isNull);
      });
    });

    test('nothing is shown while a field it needs is unknown', () {
      expect(usageLineText(null), isNull);
      expect(usageLineText(usage(libraryBytes: null)), isNull);
      expect(usageLineText(usage(waitingBytes: null)), isNull);
      expect(usageLineText(usage(librarySizesUnknown: null)), isNull);
      expect(usageLineText(usage(limit: const SizeLimitUnknown())), isNull);
      expect(
        usageLineText(
          usage(limit: const SizeLimitUnknown(), librarySizesUnknown: 2),
        ),
        isNull,
      );
    });
  });

  group('the waiting lines', () {
    UploadUsage usage({int? waitingToCheck, bool? backgroundPaused}) =>
        UploadUsage(
          waitingToCheck: waitingToCheck,
          limit: const SizeLimitUnknown(),
          backgroundPaused: backgroundPaused,
        );

    test('the number of files waiting to be checked', () {
      expect(
        waitingToCheckText(usage(waitingToCheck: 480)),
        '480 files waiting to be checked',
      );
      expect(
        waitingToCheckText(usage(waitingToCheck: 1200)),
        '1,200 files waiting to be checked',
      );
      expect(
        waitingToCheckText(usage(waitingToCheck: 1)),
        '1 file waiting to be checked',
      );
    });

    test('no line at 0 or while unknown', () {
      expect(waitingToCheckText(usage(waitingToCheck: 0)), isNull);
      expect(waitingToCheckText(usage()), isNull);
      expect(waitingToCheckText(null), isNull);
    });

    test('the busy line only while paused and files wait', () {
      const busy =
          'The server is busy. Checking is slower until it is quieter.';
      expect(
        serverBusyText(usage(waitingToCheck: 480, backgroundPaused: true)),
        busy,
      );
      expect(
        serverBusyText(usage(waitingToCheck: 1, backgroundPaused: true)),
        busy,
      );
      expect(
        serverBusyText(usage(waitingToCheck: 480, backgroundPaused: false)),
        isNull,
      );
      expect(serverBusyText(usage(waitingToCheck: 480)), isNull);
      expect(
        serverBusyText(usage(waitingToCheck: 0, backgroundPaused: true)),
        isNull,
      );
      expect(serverBusyText(usage(backgroundPaused: true)), isNull);
      expect(serverBusyText(null), isNull);
    });
  });

  group('the tally per run and per batch of another device', () {
    UploadTally tally({
      int imported = 0,
      int skipped = 0,
      int needReview = 0,
      int failed = 0,
      int waitingToCheck = 0,
      int queued = 0,
      int uploading = 0,
      int importing = 0,
      int cancelled = 0,
      int expired = 0,
    }) => UploadTally(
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

    UploadBatch batch(
      String id, {
      UploadTally? tally,
      String? label,
      int createdAt = 1,
      int? importFailed,
    }) => UploadBatch(
      batchUuid: id,
      label: label,
      createdAt: createdAt,
      updatedAt: createdAt,
      itemCount: tally?.total ?? 0,
      stateCounts: const {},
      itemsPath: '/tracks/uploads/$id/items',
      tally: tally,
      importFailed: importFailed,
    );

    UploadsOverview overview({
      List<UploadRun>? runs,
      Map<String, Map<String, int>> runCounts = const {},
      required List<UploadBatch> batches,
      Map<String, String?> batchRuns = const {},
      Map<String, String?> unsentBatchRuns = const {},
      Map<String, ({int all, int failed})> selfCancelled = const {},
      Set<String>? batchesRead,
      bool reads = true,
    }) => UploadsOverview.of(
      availability: UploadsAvailability.available,
      runs: runs ?? [_run('r1', filesFound: 100)],
      runCounts: runCounts,
      batches: {for (final b in batches) b.batchUuid: b},
      tallyReads: reads
          ? UploadTallyReads(
              batchRuns: batchRuns,
              unsentBatchRuns: unsentBatchRuns,
              selfCancelled: selfCancelled,
              batchesRead:
                  batchesRead ?? {for (final b in batches) b.batchUuid},
            )
          : null,
    );

    test('the run adds the tally of its three batches and shows the total '
        'files found, with the thousands separator', () {
      final o = overview(
        runs: [_run('r1', filesFound: 5000)],
        batches: [
          batch('b1', tally: tally(imported: 4000, needReview: 10)),
          batch('b2', tally: tally(imported: 800, failed: 16)),
          batch('b3', tally: tally(imported: 12, skipped: 131, queued: 220)),
        ],
        batchRuns: {'b1': 'r1', 'b2': 'r1', 'b3': 'r1'},
      );
      expect(
        o.runs.single.tallyLine,
        '5,000 files · 4,812 imported · 131 skipped (already in your '
        'library) · 10 need review · 16 failed · 220 queued',
      );
    });

    test('the files left are counted from the tally beside them, else from '
        'the rows', () {
      // Rows here still read transferring for 4 files the server imported.
      final o = overview(
        runs: [
          _run(
            'r1',
            filesFound: 400,
            filesPrepared: 300,
            state: 'needs_folder',
          ),
        ],
        runCounts: {
          'r1': {'allocating': 100, 'allocated': 196, 'transferring': 4},
        },
        batches: [batch('b1', tally: tally(imported: 4, queued: 196))],
        batchRuns: {'b1': 'r1'},
      );
      expect(o.runs.single.tallyLine, '400 files · 4 imported · 296 queued');
      expect(o.runs.single.filesLeft, 396);
      expect(o.runs.single.waitingForBytes, 300);
      final noReads = overview(
        runs: [
          _run(
            'r1',
            filesFound: 400,
            filesPrepared: 300,
            state: 'needs_folder',
          ),
        ],
        runCounts: {
          'r1': {'allocating': 100, 'allocated': 196, 'imported': 4},
        },
        batches: [batch('b1', tally: tally(imported: 4, queued: 196))],
        batchRuns: {'b1': 'r1'},
        reads: false,
      );
      expect(noReads.runs.single.filesLeft, 396);
      expect(
        UploadRunSummary(_run('r1', filesPrepared: 3), const {}).filesLeft,
        isNull,
      );
    });

    test('while none of the run\'s batches is read, the files left come from '
        'this device\'s rows and the tally line shows no figure the server '
        'did not give; once one is read, the tally\'s figure is used', () {
      final run = _run(
        'r1',
        filesFound: 400,
        filesPrepared: 300,
        state: 'needs_folder',
      );
      final rows = {
        'r1': {'allocated': 296, 'transferring': 4},
      };
      final none = overview(runs: [run], runCounts: rows, batches: const []);
      expect(none.runs.single.filesLeft, 100 + 300);
      expect(none.runs.single.waitingForBytes, 300);
      expect(none.runs.single.tallyLine, '400 files');
      expect(none.runs.single.tallyLine, isNot(contains('imported')));
      expect(none.runs.single.tallyLine, isNot(contains('queued')));
      final read = overview(
        runs: [run],
        runCounts: rows,
        batches: [batch('b1', tally: tally(imported: 4, queued: 296))],
        batchRuns: {'b1': 'r1'},
      );
      expect(read.runs.single.filesLeft, 100 + 296);
      expect(read.runs.single.tallyLine, '400 files · 4 imported · 296 queued');
    });

    test('while none of the run\'s batches is read, a run whose files the '
        'server already took past their bytes shows only its file count, '
        'not a partial list of groups', () {
      final o = overview(
        runs: [_run('r1', filesFound: 5000, alreadyOnServer: 30, leftOut: 12)],
        runCounts: {
          'r1': {'imported': 4958},
        },
        batches: const [],
      );
      expect(o.runs.single.tallyLine, '5,000 files');
      final unknownTotal = overview(
        runs: [_run('r1', alreadyOnServer: 30, leftOut: 12)],
        runCounts: {
          'r1': {'imported': 4958},
        },
        batches: const [],
      );
      expect(unknownTotal.runs.single.tallyLine, isNull);
    });

    test('while none of the run\'s batches is read, a file the server refused '
        'and never had does not hide the queued count', () {
      final o = overview(
        runs: [_run('r1', filesFound: 4)],
        runCounts: {
          'r1': {'allocating': 3, 'rejected': 1},
        },
        batches: const [],
      );
      expect(o.runs.single.tallyLine, '4 files · 3 queued');
    });

    test('the run\'s own counts are added: allocating to queued, already on '
        'the server to skipped, and the files left out', () {
      final o = overview(
        runs: [_run('r1', filesFound: 20, alreadyOnServer: 3, leftOut: 12)],
        runCounts: {
          'r1': {'allocating': 4, 'allocated': 1},
        },
        batches: [batch('b1', tally: tally(queued: 1, skipped: 2))],
        batchRuns: {'b1': 'r1'},
      );
      expect(
        o.runs.single.tallyLine,
        '20 files · 5 skipped (already in your library) · 5 queued · '
        '12 left out',
      );
    });

    test('the line counts what its Cancel would cancel: the files not '
        'prepared yet, the queued and the uploading', () {
      final o = overview(
        runs: [
          _run('r1', filesFound: 100, filesPrepared: 60, state: 'preparing'),
        ],
        batches: [
          batch('b1', tally: tally(imported: 45, queued: 10, uploading: 5)),
        ],
        batchRuns: {'b1': 'r1'},
      );
      expect(o.runs.single.cancelCount, 40 + 15);
      // A sending run's files never prepared cannot be added any more: the
      // box counts only the queued and the uploading.
      final sending = overview(
        runs: [_run('r1', filesFound: 100, filesPrepared: 60)],
        batches: [
          batch('b1', tally: tally(imported: 45, queued: 10, uploading: 5)),
        ],
        batchRuns: {'b1': 'r1'},
      );
      expect(sending.runs.single.cancelCount, 15);
    });

    test('a batch allocated here but not in the server\'s list yet keeps the '
        'count unknown, so the box does not say nothing is left', () {
      // Batch b1 finished and is listed; batch b2 was just allocated, its
      // files wait here, and the next list read does not hold it yet.
      final o = overview(
        runs: [_run('r1', filesFound: 100, filesPrepared: 100)],
        runCounts: {
          'r1': {'imported': 60, 'allocated': 40},
        },
        batches: [batch('b1', tally: tally(imported: 60))],
        batchRuns: {'b1': 'r1'},
        unsentBatchRuns: {'b2': 'r1'},
      );
      expect(o.runs.single.cancelCount, isNull);
      expect(o.runs.single.nothingLeftToCancel, isFalse);
      // Once the list holds b2 the count is known again.
      final listed = overview(
        runs: [_run('r1', filesFound: 100, filesPrepared: 100)],
        runCounts: {
          'r1': {'imported': 60, 'allocated': 40},
        },
        batches: [
          batch('b1', tally: tally(imported: 60)),
          batch('b2', tally: tally(queued: 40)),
        ],
        batchRuns: {'b1': 'r1', 'b2': 'r1'},
        unsentBatchRuns: {'b2': 'r1'},
      );
      expect(listed.runs.single.cancelCount, 40);
      expect(listed.runs.single.nothingLeftToCancel, isFalse);
      // A batch of another run does not make this run's count unknown.
      final other = overview(
        runs: [_run('r1', filesFound: 60, filesPrepared: 60)],
        runCounts: {
          'r1': {'imported': 60},
        },
        batches: [batch('b1', tally: tally(imported: 60))],
        batchRuns: {'b1': 'r1'},
        unsentBatchRuns: {'b9': 'r2'},
      );
      expect(other.runs.single.cancelCount, 0);
    });

    test('the line counts what is kept: the server\'s groups and the files '
        'already on the server', () {
      final o = overview(
        runs: [
          _run('r1', filesFound: 100, filesPrepared: 100, alreadyOnServer: 3),
        ],
        batches: [
          batch(
            'b1',
            tally: tally(
              imported: 4,
              skipped: 2,
              needReview: 3,
              failed: 1,
              waitingToCheck: 5,
              importing: 6,
              queued: 10,
              uploading: 5,
              cancelled: 7,
            ),
          ),
        ],
        batchRuns: {'b1': 'r1'},
      );
      expect(o.runs.single.keptCount, 4 + 2 + 3 + 3 + 1 + 5 + 6);
    });

    test('a file too large to send never reached the server: the line shows '
        'it as failed but does not count it as kept', () {
      final o = overview(
        runs: [_run('r1', filesFound: 10, filesPrepared: 10)],
        batches: [batch('b1', tally: tally(imported: 7, failed: 1))],
        batchRuns: {'b1': 'r1'},
        selfCancelled: {'r1': (all: 2, failed: 2)},
      );
      expect(o.runs.single.tallyLine, contains('3 failed'));
      expect(o.runs.single.keptCount, 8);
    });

    test('both counts are null while unknown, never 0', () {
      final unknownTally = overview(
        runs: [_run('r1', filesFound: 10, filesPrepared: 10)],
        batches: [batch('b1')],
        batchRuns: {'b1': 'r1'},
      );
      expect(unknownTally.runs.single.cancelCount, isNull);
      expect(unknownTally.runs.single.keptCount, isNull);
      final noBatch = overview(
        runs: [_run('r1', filesFound: 10, filesPrepared: 10)],
        batches: const [],
      );
      expect(noBatch.runs.single.cancelCount, isNull);
      expect(noBatch.runs.single.keptCount, isNull);
      final noReads = overview(
        runs: [_run('r1', filesFound: 10, filesPrepared: 10)],
        batches: [batch('b1', tally: tally(imported: 10))],
        batchRuns: {'b1': 'r1'},
        reads: false,
      );
      expect(noReads.runs.single.cancelCount, isNull);
      expect(noReads.runs.single.keptCount, isNull);
      final noFound = overview(
        runs: [_run('r1', filesPrepared: 10)],
        batches: [batch('b1', tally: tally(imported: 10))],
        batchRuns: {'b1': 'r1'},
      );
      expect(noFound.runs.single.cancelCount, isNull);
      expect(noFound.runs.single.keptCount, 10);
    });

    test('nothing is left to cancel when the run is done, when it has sent '
        'everything, or when it is waiting and holds nothing to cancel', () {
      UploadRunSummary summaryOf(
        String state, {
        int? found,
        int? prepared,
        UploadTally? held,
        Map<String, int> byState = const {},
      }) => overview(
        runs: [
          _run('r1', filesFound: found, filesPrepared: prepared, state: state),
        ],
        runCounts: {'r1': byState},
        batches: [if (held != null) batch('b1', tally: held)],
        batchRuns: {'b1': 'r1'},
      ).runs.single;

      expect(
        summaryOf(
          'done',
          found: 4,
          prepared: 4,
          held: tally(imported: 4),
        ).nothingLeftToCancel,
        isTrue,
      );
      expect(
        summaryOf(
          'sending',
          found: 4,
          prepared: 4,
          held: tally(imported: 4),
          byState: {'imported': 4},
        ).nothingLeftToCancel,
        isTrue,
      );
      expect(
        summaryOf(
          'preparing',
          found: 4,
          prepared: 4,
          held: tally(imported: 4),
        ).nothingLeftToCancel,
        isTrue,
      );
      expect(
        summaryOf(
          'needs_folder',
          found: 4,
          prepared: 4,
          held: tally(imported: 4),
        ).nothingLeftToCancel,
        isTrue,
      );
      expect(
        summaryOf(
          'preparing',
          found: 9,
          prepared: 4,
          held: tally(imported: 4),
        ).nothingLeftToCancel,
        isFalse,
      );
      expect(
        summaryOf(
          'sending',
          found: 4,
          prepared: 4,
          held: tally(imported: 2, queued: 2),
          byState: {'imported': 2, 'allocated': 2},
        ).nothingLeftToCancel,
        isFalse,
      );
      expect(
        summaryOf('needs_folder', found: 4, prepared: 4).nothingLeftToCancel,
        isFalse,
      );
      expect(
        summaryOf(
          'cancelled',
          found: 4,
          prepared: 4,
          held: tally(imported: 4),
        ).nothingLeftToCancel,
        isFalse,
      );
    });

    test('a run that holds an unpacked archive leaves its own file count out '
        'and starts with its groups', () {
      final o = overview(
        runs: [_run('r1', filesFound: 1)],
        runCounts: {
          'r1': {'expanded': 1},
        },
        batches: [batch('b1', tally: tally(imported: 15))],
        batchRuns: {'b1': 'r1'},
      );
      expect(o.runs.single.tallyLine, '15 imported');
    });

    test('a run whose already-on-server count is unknown adds nothing to '
        'skipped', () {
      final o = overview(
        runs: [_run('r1', filesFound: 2)],
        batches: [batch('b1', tally: tally(imported: 2))],
        batchRuns: {'b1': 'r1'},
      );
      expect(o.runs.single.tallyLine, '2 files · 2 imported');
    });

    test('"1 file" and "1 needs review"; a zero group is not shown', () {
      final o = overview(
        runs: [_run('r1', filesFound: 1)],
        batches: [batch('b1', tally: tally(needReview: 1))],
        batchRuns: {'b1': 'r1'},
      );
      expect(o.runs.single.tallyLine, '1 file · 1 needs review');
      expect(o.runs.single.tallyLine, isNot(contains('imported')));
    });

    test('every group has its words, in order', () {
      final o = overview(
        runs: [_run('r1', filesFound: 55, leftOut: 1)],
        batches: [
          batch(
            'b1',
            tally: tally(
              imported: 1,
              skipped: 2,
              needReview: 3,
              failed: 4,
              waitingToCheck: 5,
              queued: 6,
              uploading: 7,
              importing: 8,
              cancelled: 9,
              expired: 10,
            ),
          ),
        ],
        batchRuns: {'b1': 'r1'},
      );
      expect(
        o.runs.single.tallyLine,
        '55 files · 1 imported · 2 skipped (already in your library) · '
        '3 need review · 4 failed · 5 waiting to be checked · 6 queued · '
        '7 uploading · 8 importing · 9 cancelled · 10 expired · 1 left out',
      );
    });

    test('an unknown total starts the line with its first group, never '
        '"0 files"', () {
      final o = overview(
        runs: [_run('r1')],
        batches: [batch('b1', tally: tally(imported: 3, failed: 1))],
        batchRuns: {'b1': 'r1'},
      );
      expect(o.runs.single.tallyLine, '3 imported · 1 failed');
    });

    test('tallyText: null for an unknown total and no group above 0', () {
      expect(tallyText(total: null, tally: tally()), isNull);
      expect(tallyText(total: null, tally: tally(), leftOut: 2), '2 left out');
      expect(tallyText(total: 0, tally: tally()), '0 files');
      expect(
        tallyText(total: 2, tally: tally(queued: 1), needAttention: 1),
        '2 files · 1 needs attention · 1 queued',
      );
      expect(
        tallyText(total: 3, tally: tally(failed: 1), needAttention: 2),
        '3 files · 1 failed · 2 need attention',
      );
      expect(
        tallyText(total: 2, tally: tally(queued: 1), needAttention: 0),
        '2 files · 1 queued',
      );
    });

    test('a file changed or gone on this device reads as needing attention, '
        'not queued, and Cancel still counts it', () {
      final o = overview(
        runs: [_run('r1', filesFound: 8, filesPrepared: 8, state: 'sending')],
        runCounts: {
          'r1': {'imported': 6, 'source_changed': 1, 'needs_reselect': 1},
        },
        batches: [
          batch('b1', tally: tally(imported: 5)),
          batch('b2', tally: tally(imported: 1, queued: 2)),
        ],
        batchRuns: {'b1': 'r1', 'b2': 'r1'},
      );
      final run = o.runs.single;
      expect(run.tallyLine, '8 files · 6 imported · 2 need attention');
      expect(run.cancelCount, 2);
      expect(run.filesLeft, 2);
      expect(run.nothingLeftToCancel, isFalse);
      expect(run.offersCancel, isTrue);
    });

    test('while the run waits for its folder, a file that cannot be opened '
        'stays queued and a changed one needs attention', () {
      final o = overview(
        runs: [
          _run('r1', filesFound: 8, filesPrepared: 8, state: 'needs_folder'),
        ],
        runCounts: {
          'r1': {'imported': 6, 'source_changed': 1, 'needs_reselect': 1},
        },
        batches: [
          batch('b1', tally: tally(imported: 5)),
          batch('b2', tally: tally(imported: 1, queued: 2)),
        ],
        batchRuns: {'b1': 'r1', 'b2': 'r1'},
      );
      final run = o.runs.single;
      expect(
        run.tallyLine,
        '8 files · 6 imported · 1 needs attention · 1 queued',
      );
      expect(run.cancelCount, 2);
      expect(run.filesLeft, 2);
    });

    test('a file cancelled here and a changed file are each counted once', () {
      final o = overview(
        runs: [_run('r1', filesFound: 3, filesPrepared: 3, state: 'sending')],
        runCounts: {
          'r1': {'imported': 1, 'cancelled': 1, 'source_changed': 1},
        },
        // The server was not told of the cancel yet.
        batches: [batch('b1', tally: tally(imported: 1, queued: 2))],
        batchRuns: {'b1': 'r1'},
      );
      final run = o.runs.single;
      expect(
        run.tallyLine,
        '3 files · 1 imported · 1 needs attention · 1 cancelled',
      );
      expect(run.cancelCount, 1);
    });

    test('never more than the server still holds queued or uploading', () {
      final both = overview(
        runs: [_run('r1', filesFound: 3)],
        runCounts: {
          'r1': {'source_changed': 2, 'imported': 1},
        },
        batches: [
          batch('b1', tally: tally(imported: 1, queued: 1, uploading: 1)),
        ],
        batchRuns: {'b1': 'r1'},
      );
      expect(
        both.runs.single.tallyLine,
        '3 files · 1 imported · 2 need attention',
      );
      final fewer = overview(
        runs: [_run('r1', filesFound: 3)],
        runCounts: {
          'r1': {'imported': 1, 'source_changed': 2},
        },
        batches: [batch('b1', tally: tally(imported: 2, queued: 1))],
        batchRuns: {'b1': 'r1'},
      );
      expect(
        fewer.runs.single.tallyLine,
        '3 files · 2 imported · 1 needs attention',
      );
    });

    test('a changed file the server no longer counts as queued leaves the '
        'other waiting files queued', () {
      final o = overview(
        runs: [_run('r1', filesFound: 3, filesPrepared: 3, state: 'sending')],
        runCounts: {
          'r1': {'source_changed': 1, 'allocated': 2},
        },
        // The changed file has expired on the server; the other two wait for
        // their bytes.
        batches: [batch('b1', tally: tally(queued: 2, expired: 1))],
        batchRuns: {'b1': 'r1'},
      );
      expect(o.runs.single.tallyLine, '3 files · 2 queued · 1 expired');
    });

    test('a held batch with no tally, or no reads yet, gives the run no '
        'line', () {
      final noTally = overview(
        batches: [
          batch('b1'),
          batch('b2', tally: tally(imported: 1)),
        ],
        batchRuns: {'b1': 'r1', 'b2': 'r1'},
      );
      expect(noTally.runs.single.tallyLine, isNull);
      final unread = overview(
        batches: [batch('b2', tally: tally(imported: 1))],
        reads: false,
      );
      expect(unread.runs.single.tallyLine, isNull);
      expect(unread.runs.single.importFailed, isNull);
      expect(unread.otherBatches, isEmpty);
    });

    test('a batch of the run the list does not hold yet adds nothing, '
        'its prepared files are queued', () {
      final o = overview(
        runs: [_run('r1', filesFound: 3)],
        runCounts: {
          'r1': {'allocating': 3},
        },
        batches: const [],
      );
      expect(o.runs.single.tallyLine, '3 files · 3 queued');
    });

    test('a batch of no run of this device shows its own line, titled with '
        'its label or "Other upload", newest first', () {
      final o = overview(
        batches: [
          batch('old', tally: tally(imported: 2, failed: 1), createdAt: 5),
          batch(
            'new',
            tally: tally(imported: 10, needReview: 1, expired: 4),
            label: 'Phone upload',
            createdAt: 9,
          ),
          batch('mine', tally: tally(imported: 1)),
          batch('adopted', tally: tally(imported: 7), createdAt: 7),
          batch('unknown', createdAt: 8),
        ],
        batchRuns: {'old': null, 'mine': 'r1', 'adopted': null},
      );
      expect(o.otherBatches.map((b) => b.batchUuid), ['new', 'adopted', 'old']);
      expect(o.otherBatches.map((b) => b.title), [
        'Phone upload',
        'Other upload',
        'Other upload',
      ]);
      expect(
        o.otherBatches.first.tallyLine,
        '15 files · 10 imported · 1 needs review · 4 expired',
      );
      expect(o.otherBatches.last.tallyLine, '3 files · 2 imported · 1 failed');
    });

    test('batches of no run made in the same second keep a fixed order, the '
        'later batch id first', () {
      final o = overview(
        batches: [
          batch('b-1', tally: tally(imported: 1), createdAt: 5),
          batch('b-2', tally: tally(imported: 2), createdAt: 5),
        ],
        batchRuns: {'b-1': null, 'b-2': null},
      );
      expect(o.otherBatches.map((b) => b.batchUuid), ['b-2', 'b-1']);
    });

    test('a batch the reads have not covered is in no line', () {
      final o = overview(
        runs: [_run('r1')],
        batches: [
          batch('b1', tally: tally(imported: 3, failed: 1)),
          batch('b2', tally: tally(imported: 5, needReview: 2), createdAt: 9),
        ],
        batchRuns: {'b1': 'r1'},
        batchesRead: {'b1'},
      );
      expect(o.otherBatches, isEmpty);
      expect(o.runs.single.tallyLine, '3 imported · 1 failed');
    });

    test('a run\'s importFailed adds the batches that carry it, is null when '
        'none does, and a batch of no run carries its own', () {
      final o = overview(
        runs: [_run('r1', filesFound: 9), _run('r2', filesFound: 1)],
        batches: [
          batch('b1', tally: tally(needReview: 2), importFailed: 2),
          batch('b2', tally: tally(needReview: 3), importFailed: 3),
          batch('b3', tally: tally(imported: 4)),
          batch('b4', tally: tally(imported: 1)),
          batch('o1', tally: tally(needReview: 1), importFailed: 1),
          batch('o2', tally: tally(needReview: 1)),
        ],
        batchRuns: {
          'b1': 'r1',
          'b2': 'r1',
          'b3': 'r1',
          'b4': 'r2',
          'o1': null,
          'o2': null,
        },
      );
      expect(o.runs.first.importFailed, 5);
      expect(o.runs.last.importFailed, isNull);
      final byId = {for (final b in o.otherBatches) b.batchUuid: b};
      expect(byId['o1']!.importFailed, 1);
      expect(byId['o2']!.importFailed, isNull);
    });

    test('a run\'s reviewBatchUuid is its oldest listed batch that has files '
        'to review, null when none; a batch of no run has its own when files '
        'need review', () {
      final o = overview(
        runs: [_run('r1', filesFound: 9), _run('r2', filesFound: 1)],
        batches: [
          batch('newer', tally: tally(needReview: 2), createdAt: 9),
          batch('older', tally: tally(needReview: 1), createdAt: 4),
          batch('clean', tally: tally(imported: 3), createdAt: 1),
          batch('r2b', tally: tally(imported: 1)),
          batch('o1', tally: tally(needReview: 1)),
          batch('o2', tally: tally(imported: 1)),
        ],
        batchRuns: {
          'newer': 'r1',
          'older': 'r1',
          'clean': 'r1',
          'r2b': 'r2',
          'o1': null,
          'o2': null,
        },
      );
      expect(o.runs.first.reviewBatchUuid, 'older');
      expect(o.runs.last.reviewBatchUuid, isNull);
      final byId = {for (final b in o.otherBatches) b.batchUuid: b};
      expect(byId['o1']!.reviewBatchUuid, 'o1');
      expect(byId['o2']!.reviewBatchUuid, isNull);
    });

    test('a run lists every listed batch with files to review, oldest first, '
        'equal times by batch uuid', () {
      final o = overview(
        runs: [_run('r1', filesFound: 9), _run('r2', filesFound: 1)],
        batches: [
          batch('newer', tally: tally(needReview: 2), createdAt: 9),
          batch('tie-b', tally: tally(needReview: 1), createdAt: 4),
          batch('older', tally: tally(needReview: 1), createdAt: 4),
          batch('clean', tally: tally(imported: 3), createdAt: 1),
          batch('r2b', tally: tally(imported: 1)),
        ],
        batchRuns: {
          'newer': 'r1',
          'tie-b': 'r1',
          'older': 'r1',
          'clean': 'r1',
          'r2b': 'r2',
        },
      );
      expect(o.runs.first.reviewBatchUuids, ['older', 'tie-b', 'newer']);
      expect(o.runs.first.reviewBatchUuid, 'older');
      expect(o.runs.first.tallyLine, contains('4 need review'));
      expect(o.runs.last.reviewBatchUuids, isEmpty);
    });

    test('a sending upload whose files are all imported or held for review '
        'is finished: no Cancel, and it keeps its need-review count and '
        'Review tags', () {
      final o = overview(
        runs: [_run('r1', filesFound: 45)],
        runCounts: {
          'r1': {
            ServerItemState.imported: 40,
            ServerItemState.reviewReady: 4,
            ServerItemState.duplicateConflict: 1,
          },
        },
        batches: [batch('b1', tally: tally(imported: 40, needReview: 5))],
        batchRuns: {'b1': 'r1'},
      );
      final run = o.runs.single;
      expect(run.state, UploadRunState.sending);
      expect(run.nothingLeftToDo, isTrue);
      expect(run.offersCancel, isFalse);
      expect(run.tallyLine, '45 files · 40 imported · 5 need review');
      expect(run.reviewBatchUuid, 'b1');
    });

    test('a sending upload whose files are all imported is finished before '
        'its stored state has caught up', () {
      final o = overview(
        runs: [_run('r1', filesFound: 15)],
        runCounts: {
          'r1': {ServerItemState.imported: 15},
        },
        batches: [batch('b1', tally: tally(imported: 15))],
        batchRuns: {'b1': 'r1'},
      );
      expect(o.runs.single.offersCancel, isFalse);
      expect(o.runs.single.tallyLine, '15 files · 15 imported');
    });

    test('a sending upload with one file still to send, or one still being '
        'checked on the server, keeps Cancel', () {
      for (final open in [
        UploadIntentState.transferring,
        ServerItemState.validating,
      ]) {
        final o = overview(
          runs: [_run('r1', filesFound: 6)],
          runCounts: {
            'r1': {
              ServerItemState.imported: 4,
              ServerItemState.reviewReady: 1,
              open: 1,
            },
          },
          batches: [batch('b1', tally: tally(imported: 4, needReview: 1))],
          batchRuns: {'b1': 'r1'},
        );
        expect(o.runs.single.nothingLeftToDo, isFalse, reason: open);
        expect(o.runs.single.offersCancel, isTrue, reason: open);
      }
    });

    test('a preparing upload, or one waiting for its folder, keeps Cancel '
        'whatever its files', () {
      for (final state in [
        UploadRunState.preparing,
        UploadRunState.needsFolder,
      ]) {
        final o = overview(
          runs: [_run('r1', filesFound: 3, state: state)],
          runCounts: {
            'r1': {ServerItemState.imported: 1},
          },
          batches: const [],
        );
        expect(o.runs.single.offersCancel, isTrue, reason: state);
      }
    });

    test('a file the app cancelled itself is not shown as cancelled: the '
        'size refusal is added to failed, the limit refusal is in the '
        'limit\'s line', () {
      final o = overview(
        runs: [_run('r1', filesFound: 10)],
        runCounts: {
          'r1': {'failed': 2},
        },
        batches: [batch('b1', tally: tally(cancelled: 2, imported: 8))],
        batchRuns: {'b1': 'r1'},
        selfCancelled: {'r1': (all: 2, failed: 1)},
      );
      final line = o.runs.single.tallyLine!;
      expect(line, isNot(contains('cancelled')));
      expect(line, contains('1 failed'));
      expect(line, '10 files · 8 imported · 1 failed');
    });

    test('files a Cancel ended before the server had them are counted once, '
        'so the line and the not-added count account for every file found', () {
      final o = overview(
        runs: [
          _run('r1', filesFound: 400, filesPrepared: 150, state: 'cancelled'),
        ],
        runCounts: {
          'r1': {'imported': 125, 'cancelled': 25},
        },
        batches: [batch('b1', tally: tally(imported: 125))],
        batchRuns: {'b1': 'r1'},
      );
      expect(
        o.runs.single.tallyLine,
        '400 files · 125 imported · 25 cancelled',
      );
      expect(o.runs.single.notAddedLine, '250 files were not added.');
      // The server's own cancelled files are not added to them again.
      final mixed = overview(
        runs: [
          _run('r1', filesFound: 400, filesPrepared: 160, state: 'cancelled'),
        ],
        runCounts: {
          'r1': {'imported': 125, 'cancelled': 35},
        },
        batches: [batch('b1', tally: tally(imported: 125, cancelled: 10))],
        batchRuns: {'b1': 'r1'},
      );
      expect(
        mixed.runs.single.tallyLine,
        '400 files · 125 imported · 35 cancelled',
      );
    });

    test('a file the person cancelled whose server was not told yet counts '
        'as cancelled, not queued: one the server never had, and one its '
        'tally still holds as waiting for its bytes', () {
      // Never sent: no batch of the server holds it.
      final never = overview(
        runs: [_run('r1', filesFound: 3)],
        runCounts: {
          'r1': {'allocating': 2, 'cancelling': 1},
        },
        batches: const [],
      );
      expect(never.runs.single.tallyLine, '3 files · 2 queued · 1 cancelled');
      // Sent: the server's tally still holds it as queued or uploading.
      for (final (held, line) in [
        (tally(queued: 3), '3 files · 2 queued · 1 cancelled'),
        (
          tally(queued: 2, uploading: 1),
          '3 files · 1 queued · 1 uploading · 1 cancelled',
        ),
      ]) {
        final sent = overview(
          runs: [_run('r1', filesFound: 3)],
          runCounts: {
            'r1': {'allocated': 1, 'transferring': 1, 'cancelling': 1},
          },
          batches: [batch('b1', tally: held)],
          batchRuns: {'b1': 'r1'},
        );
        expect(sent.runs.single.tallyLine, line);
        expect(sent.runs.single.filesLeft, 2);
      }
      // The server told and its answer not written yet: counted once.
      final told = overview(
        runs: [_run('r1', filesFound: 3)],
        runCounts: {
          'r1': {'allocated': 2, 'cancelling': 1},
        },
        batches: [batch('b1', tally: tally(queued: 2, cancelled: 1))],
        batchRuns: {'b1': 'r1'},
      );
      expect(told.runs.single.tallyLine, '3 files · 2 queued · 1 cancelled');
    });

    test('a file cancelled here whose cancel the server answered after its '
        'last tally is counted once', () {
      // The server's last tally still holds it as queued; this device's row
      // is cancelled.
      final late = overview(
        runs: [_run('r1', filesFound: 3)],
        runCounts: {
          'r1': {'allocated': 2, 'cancelled': 1},
        },
        batches: [batch('b1', tally: tally(queued: 3))],
        batchRuns: {'b1': 'r1'},
      );
      expect(late.runs.single.tallyLine, '3 files · 2 queued · 1 cancelled');
      expect(late.runs.single.cancelCount, 2);
      // The server counts it already: nothing moves.
      final counted = overview(
        runs: [_run('r1', filesFound: 3)],
        runCounts: {
          'r1': {'allocated': 2, 'cancelled': 1},
        },
        batches: [batch('b1', tally: tally(queued: 2, cancelled: 1))],
        batchRuns: {'b1': 'r1'},
      );
      expect(counted.runs.single.tallyLine, '3 files · 2 queued · 1 cancelled');
      expect(counted.runs.single.cancelCount, 2);
      // No batch read yet: the run's own rows count it.
      final unread = overview(
        runs: [_run('r1', filesFound: 3)],
        runCounts: {
          'r1': {'allocating': 2, 'cancelled': 1},
        },
        batches: const [],
      );
      expect(unread.runs.single.tallyLine, '3 files · 2 queued · 1 cancelled');
    });

    test('a cancel the person made stays, and the count never goes below '
        '0', () {
      final o = overview(
        runs: [_run('r1', filesFound: 10), _run('r2', filesFound: 5)],
        batches: [
          batch('b1', tally: tally(cancelled: 3)),
          batch('b2', tally: tally(cancelled: 1)),
        ],
        batchRuns: {'b1': 'r1', 'b2': 'r2'},
        selfCancelled: {'r1': (all: 1, failed: 0), 'r2': (all: 3, failed: 0)},
      );
      expect(o.runs.first.tallyLine, '10 files · 2 cancelled');
      expect(o.runs.last.tallyLine, '5 files');
    });
  });

  group('the batches whose files are still waiting for their bytes', () {
    late AppDatabase db;
    late UploadIntentStore store;
    late String token;

    setUp(() async {
      db = testDatabase();
      token = await seedTestBinding(db, reconciled: true);
      store = UploadIntentStore(
        db: db,
        binding: ServerBindingRepository(db),
        clock: FakeClock(startUtcMs: 7000),
      );
    });

    tearDown(() async => db.close());

    test('a batch whose only waiting file changed on the device is counted, '
        'as Cancel would cancel it', () async {
      await store.insertAll(token, [
        newIntent('i-1', batch: 'b-changed', runId: 'r1'),
      ], state: UploadIntentState.sourceChanged);
      await store.insertAll(token, [
        newIntent('i-2', batch: 'b-sent', runId: 'r1'),
      ], state: UploadIntentState.allocated);
      await store.insertAll(token, [
        newIntent('i-3', batch: 'b-done', runId: 'r1'),
      ], state: ServerItemState.imported);

      expect(await store.unsentBatchRuns(token), {
        'b-changed': 'r1',
        'b-sent': 'r1',
      });
    });
  });
}
