// The one function that turns an upload item's state and error code into
// the words a user reads. Plain words only: no codes, paths, IDs or raw
// server text.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart'
    show TokenWithheldException;
import 'package:frontend/api/gated_send.dart' show BindingNotVerified;
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/library_permission_text.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart'
    show archivesNotIncludedText;
import 'package:frontend/services/uploads/upload_manager.dart'
    show LeftOutReason, ReselectOutcome, RetryOutcome;
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart' show overviewOfIntents;

UploadTally _tally({
  int imported = 0,
  int needReview = 0,
  int waitingToCheck = 0,
  int queued = 0,
  int uploading = 0,
  int importing = 0,
  int cancelled = 0,
}) => UploadTally(
  imported: imported,
  skipped: 0,
  needReview: needReview,
  failed: 0,
  waitingToCheck: waitingToCheck,
  queued: queued,
  uploading: uploading,
  importing: importing,
  cancelled: cancelled,
  expired: 0,
);

UploadBatch _batch(String id, UploadTally? tally) => UploadBatch(
  batchUuid: id,
  label: null,
  createdAt: 1,
  updatedAt: 1,
  itemCount: tally?.total ?? 0,
  stateCounts: const {},
  tally: tally,
);

const _states = [
  // local
  'allocating', 'allocated', 'transferring', 'source_changed',
  'needs_reselect', 'rejected', 'cancelling', 'review_submitted',
  'on_other_device',
  // server
  'receiving', 'validating', 'review_ready', 'committing', 'imported',
  'duplicate', 'expanded', 'failed', 'duplicate_conflict', 'expired',
  'cancelled',
];

const _codes = <String?>[
  null,
  'upload_slots_busy',
  'upload_interrupted',
  'upload_idle_timeout',
  'upload_incomplete',
  'upload_too_large',
  'upload_limit_exceeded',
  'upload_digest_mismatch',
  'upload_length_mismatch',
  'upload_write_failed',
  'upload_item_not_receivable',
  'upload_item_cancelled',
  'source_changed',
  'source_unavailable',
  'some_future_code',
  '/Users/someone/Music/secret.flac',
  '3f2b1c9e-0000-4000-8000-000000000000',
];

/// Text a user must never see: a snake_case code, a path, a UUID.
final _leak = RegExp(r'[a-z]+_[a-z_]+|/[A-Za-z]|[0-9a-f]{8}-[0-9a-f]{4}-');

const _unsentRows = <UploadItemState, int>{.allocating: 100, .allocated: 196};

void main() {
  group('the reason a file is held', () {
    test('each reason has its own line for a review_ready item', () {
      expect(
        uploadStatusText(.reviewReady, holdReason: UploadHoldReason.needsTags),
        'Missing a title or an artist',
      );
      expect(
        uploadStatusText(
          .reviewReady,
          holdReason: UploadHoldReason.checkIncomplete,
        ),
        'Could not be imported automatically',
      );
      expect(
        uploadStatusText(
          .reviewReady,
          holdReason: UploadHoldReason.importFailed,
        ),
        'Import failed',
      );
      expect(
        uploadStatusText(
          .reviewReady,
          holdReason: UploadHoldReason.sameAudioOtherTags,
        ),
        'Same audio as a track in your library, with other tags',
      );
    });

    test('no reason reads Ready for review', () {
      expect(uploadStatusText(.reviewReady), 'Ready for review');
      expect(holdReasonText(null), 'Ready for review');
    });

    test('a library change keeps its own line, whatever the reason', () {
      expect(
        uploadStatusText(
          .reviewReady,
          errorCode: 'upload_library_changed',
          holdReason: UploadHoldReason.importFailed,
        ),
        "Can't be imported",
      );
    });

    test('a server-made duplicate_conflict keeps Needs a decision', () {
      expect(
        uploadStatusText(
          .duplicateConflict,
          holdReason: UploadHoldReason.sameAudioOtherTags,
        ),
        'Needs a decision',
      );
    });

    test('uploadItemTexts passes the reason to the status line', () {
      final t = uploadItemTexts(
        UploadItemState.reviewReady,
        bytesHere: true,
        paused: false,
        fromOtherDevice: false,
        holdReason: UploadHoldReason.importFailed,
      );
      expect(t.status, 'Import failed');
    });
  });

  group('status', () {
    test('every state has its own plain status', () {
      expect(uploadStatusText(.allocating), 'Waiting');
      expect(uploadStatusText(.allocated), 'Waiting');
      expect(uploadStatusText(.transferring), 'Uploading');
      expect(uploadStatusText(.receiving), 'Uploading');
      expect(uploadStatusText(.validating), 'Checking');
      expect(uploadStatusText(.reviewReady), 'Ready for review');
      expect(uploadStatusText(.committing), 'Importing');
      expect(uploadStatusText(.imported), 'Imported');
      expect(uploadStatusText(.duplicate), 'Already in your library');
      expect(uploadStatusText(.expanded), 'Archive unpacked');
      expect(uploadStatusText(.failed), 'Failed');
      expect(uploadStatusText(.duplicateConflict), 'Needs a decision');
      expect(uploadStatusText(.expired), 'Expired');
      expect(uploadStatusText(.cancelled), 'Cancelled');
      expect(uploadStatusText(.cancelling), 'Cancelling');
      expect(uploadStatusText(.sourceChanged), 'File changed');
      expect(uploadStatusText(.needsReselect), 'Reselect file to retry');
      expect(uploadStatusText(.rejected), 'Not accepted');
    });

    test('a busy slot is "Waiting for the server", not an error', () {
      expect(
        uploadStatusText(.allocated, errorCode: 'upload_slots_busy'),
        'Waiting for the server',
      );
      expect(
        uploadDetailText(.allocated, errorCode: 'upload_slots_busy'),
        isNot(contains('failed')),
      );
    });

    test('an interrupted transfer says it will start again', () {
      for (final code in [
        'upload_interrupted',
        'upload_idle_timeout',
        'upload_incomplete',
      ]) {
        expect(uploadStatusText(.allocated, errorCode: code), 'Waiting');
        expect(
          uploadDetailText(.allocated, errorCode: code),
          'The upload was interrupted. It will start again.',
        );
      }
    });

    test('a state this client does not know reads as unknown', () {
      expect(uploadStatusText(.unknown), 'Unknown status');
      expect(uploadDetailText(.unknown), isNull);
    });
  });

  group('storage limit', () {
    test('a rejected and a failed file read the file sentence, with the '
        'status words of their state', () {
      for (final state in ['rejected', 'failed']) {
        expect(
          uploadDetailText(
            .of(state),
            errorCode: 'storage_limit_exceeded',
            displayName: 'Song.flac',
          ),
          storageLimitFileText,
          reason: state,
        );
        expect(
          uploadDetailText(.of(state), errorCode: 'storage_limit_exceeded'),
          storageLimitFileText,
          reason: '$state without a name',
        );
      }
      expect(
        uploadStatusText(.rejected, errorCode: 'storage_limit_exceeded'),
        'Not accepted',
      );
      expect(
        uploadStatusText(.failed, errorCode: 'storage_limit_exceeded'),
        'Failed',
      );
    });

    test('a failed row named Album.ZIP reads the archive sentence, whatever '
        'the case', () {
      for (final name in ['Album.ZIP', 'album.zip', 'Album.Zip']) {
        expect(
          uploadDetailText(
            .failed,
            errorCode: 'storage_limit_exceeded',
            displayName: name,
          ),
          storageLimitArchiveText,
          reason: name,
        );
      }
      expect(
        uploadDetailText(
          .failed,
          errorCode: 'storage_limit_exceeded',
          displayName: 'zip.flac',
        ),
        storageLimitFileText,
      );
    });

    test('uploadItemTexts passes the name to the detail', () {
      final texts = uploadItemTexts(
        UploadItemState.failed,
        errorCode: 'storage_limit_exceeded',
        bytesHere: true,
        paused: false,
        fromOtherDevice: false,
        displayName: 'Album.ZIP',
      );
      expect(texts.status, 'Failed');
      expect(texts.detail, storageLimitArchiveText);
    });

    test('the two sentences are the approved words', () {
      expect(
        storageLimitFileText,
        "This upload would take your library past its storage limit. Delete "
        "tracks or ask the server's admin to raise it.",
      );
      expect(
        storageLimitArchiveText,
        "This archive would take your library past its storage limit. "
        "Nothing was unpacked. Delete tracks or ask the server's admin to "
        "raise the limit.",
      );
    });
  });

  group('detail', () {
    test('states that explain themselves have no detail', () {
      for (final s in [
        'allocating',
        'transferring',
        'receiving',
        'validating',
        'review_ready',
        'committing',
        'imported',
        'duplicate',
        'expanded',
        'cancelled',
        'cancelling',
      ]) {
        expect(uploadDetailText(.of(s)), isNull, reason: s);
      }
      expect(uploadDetailText(.allocated), isNull);
    });

    test('the reselect states tell the user what to do', () {
      expect(
        uploadDetailText(.needsReselect),
        'This app can no longer open the file. Pick the same file again to '
        'continue.',
      );
      expect(
        uploadDetailText(.sourceChanged),
        'The file changed after it was picked. Pick the original file again, '
        'or cancel it and add it again.',
      );
    });

    test('failed and rejected items explain the server error in words', () {
      for (final state in ['failed', 'rejected']) {
        expect(
          uploadDetailText(.of(state), errorCode: 'upload_too_large'),
          'This file is larger than the server accepts.',
        );
        expect(
          uploadDetailText(.of(state), errorCode: 'upload_limit_exceeded'),
          'This upload is over a limit set by the server.',
        );
        expect(
          uploadDetailText(.of(state), errorCode: 'upload_digest_mismatch'),
          'The server received different bytes than the file you picked.',
        );
        expect(
          uploadDetailText(.of(state), errorCode: 'upload_length_mismatch'),
          'The server received different bytes than the file you picked.',
        );
        expect(
          uploadDetailText(.of(state), errorCode: 'upload_write_failed'),
          'The server could not store the file.',
        );
        expect(
          uploadDetailText(.of(state), errorCode: 'upload_item_not_receivable'),
          'The server no longer accepts this file.',
        );
        expect(
          uploadDetailText(.of(state), errorCode: 'source_unavailable'),
          "The file couldn't be read.",
        );
        // Unknown, missing or hostile codes: one generic sentence.
        for (final code in [
          null,
          'some_future_code',
          '/Users/someone/Music/x.flac',
        ]) {
          expect(
            uploadDetailText(.of(state), errorCode: code),
            "The upload couldn't be completed.",
            reason: '$state $code',
          );
        }
      }
    });

    test('a failed archive with files still held says what to do', () {
      const sentence =
          'Some files from this archive are still held on the server. '
          'Cancel the archive, then add it again.';
      expect(
        uploadDetailText(.failed, errorCode: 'upload_archive_children_held'),
        sentence,
      );
      expect(retryOutcomeText(RetryOutcome.archiveChildrenHeld), sentence);
      expect(
        retryOutcomeText(RetryOutcome.notRetryable),
        "This file can't be retried.",
      );
    });

    test('duplicate_conflict and expired explain what happened', () {
      expect(
        uploadDetailText(.duplicateConflict),
        'A matching track was added to your library after review.',
      );
      expect(
        uploadDetailText(.expired),
        'This file was kept too long without being imported. Add it again '
        'to upload it.',
      );
    });
  });

  test('no state and code ever produce a code, a path or an ID', () {
    for (final state in [..._states, 'teleporting']) {
      for (final code in _codes) {
        final status = uploadStatusText(.of(state), errorCode: code);
        final detail = uploadDetailText(.of(state), errorCode: code);
        for (final text in [status, ?detail]) {
          expect(text, isNot(matches(_leak)), reason: '$state / $code');
          expect(text.trim(), isNotEmpty);
        }
      }
    }
  });

  test('left-out reasons', () {
    expect(leftOutReasonText(LeftOutReason.empty), 'The file is empty.');
    expect(
      leftOutReasonText(LeftOutReason.tooLarge),
      'The file is larger than the server accepts.',
    );
    expect(
      leftOutReasonText(LeftOutReason.unreadable),
      "The file couldn't be read.",
    );
    expect(
      leftOutReasonText(LeftOutReason.changedWhileReading),
      'The file changed while it was being read.',
    );
  });

  test('reselect outcomes', () {
    expect(reselectOutcomeText(ReselectOutcome.accepted), isNull);
    expect(reselectOutcomeText(ReselectOutcome.notNeeded), isNull);
    expect(
      reselectOutcomeText(ReselectOutcome.differentFile),
      "That's a different file. Pick the same file that was added.",
    );
    expect(
      reselectOutcomeText(ReselectOutcome.unreadable),
      "That file couldn't be read.",
    );
  });

  test('a transfer without a network is paused; other states ignore it', () {
    expect(uploadStatusText(.transferring, paused: true), 'Paused');
    expect(uploadStatusText(.receiving, paused: true), 'Paused');
    expect(uploadStatusText(.reviewReady, paused: true), 'Ready for review');
    expect(
      uploadStatusText(
        .allocated,
        errorCode: 'upload_slots_busy',
        paused: true,
      ),
      'Waiting for the server',
    );
  });

  // A transfer the server refused for space stays `allocated` and is sent
  // again on its own (paced); it says so, never a bare "Queued".
  group('a transfer waiting for space', () {
    test('status and detail per storage refusal', () {
      expect(
        uploadStatusText(.allocated, errorCode: 'insufficient_storage'),
        'Waiting for space',
      );
      expect(
        uploadDetailText(.allocated, errorCode: 'insufficient_storage'),
        "The server doesn't have enough free space right now. This file "
        'will be sent when space is free.',
      );
      // Unknown is not a shortage.
      const unknown = 'free_space_unknown';
      final status = uploadStatusText(.allocated, errorCode: unknown);
      expect(status, 'Waiting for the server');
      expect(
        uploadDetailText(.allocated, errorCode: unknown),
        "The server can't check its free space right now. This file will "
        'be sent when it can.',
      );
    });
  });

  // A failed file the server lost and this device cannot find has no Cancel
  // to follow: it is added again.
  test('a lost server copy with no local file says to add the file again', () {
    const text =
        'The server no longer has the received file, and this '
        'device cannot find it. Add the file again to upload it.';
    expect(
      uploadDetailText(
        .failed,
        errorCode: 'upload_source_missing',
        bytesHere: false,
      ),
      text,
    );
    expect(
      uploadDetailText(
        .failed,
        errorCode: 'upload_source_missing',
        bytesHere: false,
        retryOffered: false,
      ),
      text,
    );
  });

  // A screen that offers no Retry does not tell the person to try again.
  group('a screen without Retry does not say Try again', () {
    for (final code in [
      'probe_timeout',
      'probe_unavailable',
      'upload_validation_failed',
      'insufficient_storage',
      'free_space_unknown',
    ]) {
      test(code, () {
        final withRetry = uploadDetailText(.failed, errorCode: code)!;
        final without = uploadDetailText(
          .failed,
          errorCode: code,
          retryOffered: false,
        )!;
        expect(withRetry, contains('Try again'));
        expect(without, isNot(contains('Try again')));
        expect(
          without,
          uploadDetailText(.failed, errorCode: code, fromArchive: true),
        );
      });
    }

    test('a lost server copy with the bytes here', () {
      expect(
        uploadDetailText(
          .failed,
          errorCode: 'upload_source_missing',
          retryOffered: false,
        ),
        'The server no longer has the received file.',
      );
      expect(
        uploadDetailText(.failed, errorCode: 'upload_source_missing'),
        'The server no longer has the received file. Try again to send it.',
      );
    });
  });

  // The Uploads row names Try again only while a retry can be made now; its
  // Retry button is the same whether the sentence names it or not.
  group('the row of a failed lost server copy with the bytes here', () {
    UploadRow rowOf(UploadsAvailability availability) => overviewOfIntents(
      intents: [
        intentRecord(
          'i-1',
          state: 'failed',
          lastErrorCode: 'upload_source_missing',
          lastErrorRetryable: true,
          localBindingId: 'bind-1',
          expectedSha256: 'ab' * 32,
        ),
      ],
      progress: const {},
      availability: availability,
    ).rows.single;

    test('online it says Try again to send it', () {
      final row = rowOf(UploadsAvailability.available);
      expect(
        row.detailText,
        'The server no longer has the received file. Try again to send it.',
      );
      expect(row.canRetry, isTrue);
    });

    test('offline it reads the sentence without the clause', () {
      final row = rowOf(UploadsAvailability.offline);
      expect(row.detailText, 'The server no longer has the received file.');
      expect(row.offersRetry, isTrue);
      expect(row.canRetry, isFalse);
    });
  });

  // The archive's file list offers no Retry or Cancel for a file,
  // so a failed file of an unpacked archive is never told to try again; a
  // single file keeps its text.
  group('a failed file of an archive is not told to try again', () {
    const texts = <String, (String, String)>{
      'probe_timeout': (
        "The server couldn't check this file in time. Try again.",
        "The server couldn't check this file in time.",
      ),
      'probe_unavailable': (
        "The server can't check files right now. Try again later.",
        "The server can't check files right now.",
      ),
      'upload_validation_failed': (
        "The server couldn't finish checking this file. Try again.",
        "The server couldn't finish checking this file.",
      ),
      'insufficient_storage': (
        "The server doesn't have enough free space. Try again later.",
        "The server doesn't have enough free space.",
      ),
      'free_space_unknown': (
        "The server can't check its free space right now. Try again later.",
        "The server can't check its free space right now.",
      ),
    };
    for (final MapEntry(key: code, value: (single, archive)) in texts.entries) {
      test(code, () {
        for (final state in ['failed', 'rejected']) {
          expect(
            uploadDetailText(.of(state), errorCode: code, fromArchive: true),
            archive,
            reason: '$state, a file of an archive',
          );
          expect(
            uploadDetailText(.of(state), errorCode: code),
            single,
            reason: '$state, a single file',
          );
        }
      });
    }
  });

  // A row whose batch the server pruned (404 `upload_batch_not_found`) ends
  // as `expired`. Its real end is unknown (an item left `committing` was
  // most likely imported), so the detail must not claim it was never
  // imported.
  test('a forgotten batch does not claim the file was never '
      'imported', () {
    expect(
      uploadStatusText(.expired, errorCode: 'upload_batch_not_found'),
      'Expired',
    );
    expect(
      uploadDetailText(.expired, errorCode: 'upload_batch_not_found'),
      'The server no longer has a record of this upload. Check your '
      "library, and add the file again if it isn't there.",
    );
  });

  // A transfer the server could not store stays `allocated` and is sent
  // again on its own; it says so, never a bare "Queued".
  test('a transfer the server could not store', () {
    expect(
      uploadStatusText(.allocated, errorCode: 'upload_write_failed'),
      'Waiting for the server',
    );
    expect(
      uploadDetailText(.allocated, errorCode: 'upload_write_failed'),
      "The server couldn't store the file. It will be sent again.",
    );
  });

  group('runLine', () {
    UploadRun run(
      String state, {
      int? found = 5012,
      int? prepared = 340,
      int? notSent,
    }) => UploadRun(
      runId: 'r-1',
      localBindingId: 'bind',
      kind: 'files',
      label: 'Selected files',
      rootPath: null,
      autoImport: false,
      state: state,
      filesFound: found,
      bytesFound: null,
      filesPrepared: prepared,
      alreadyOnServer: null,
      leftOut: null,
      notSentLimit: notSent,
      createdAt: 0,
      updatedAt: 0,
    );

    // The line of a run as the page words it: from the run's summary.
    String? lineOf(
      UploadRun r, {
      required bool connected,
      Map<UploadItemState, int> rows = const {},
    }) => runLine(UploadRunSummary(r, rows), connected: connected);

    test('a sending run with nothing left to do reads as a finished one: no '
        'pause line, connected or not', () {
      final finished = UploadRunSummary(run('sending'), {.imported: 3});
      expect(finished.nothingLeftToDo, isTrue);
      expect(runLine(finished, connected: false), isNull);
      expect(runLine(finished, connected: true), isNull);
      // With a file still to send the same run is paused.
      expect(
        runLine(
          UploadRunSummary(run('sending'), {.allocated: 1}),
          connected: false,
        ),
        'Paused: not connected to the server',
      );
    });

    test('a preparing run whose files wait for the server reads "Waiting '
        'for the server to answer"', () {
      final r = run('preparing', found: 1, prepared: 0);
      expect(
        runLine(
          UploadRunSummary(r, const {}, waitingForServer: true),
          connected: true,
        ),
        'Waiting for the server to answer',
      );
      expect(
        runLine(
          UploadRunSummary(r, const {}, waitingForServer: true),
          connected: false,
        ),
        'Paused: not connected to the server',
      );
      expect(
        runLine(
          UploadRunSummary(r, const {}, waitingForServer: false),
          connected: true,
        ),
        'Preparing 0 of 1',
      );
    });

    test(
      'preparing and connected: the progress, with a thousands separator',
      () {
        expect(
          lineOf(run('preparing'), connected: true),
          'Preparing 340 of 5,012',
        );
      },
    );

    test('a recount never shows more prepared than found', () {
      expect(
        lineOf(run('preparing', found: 4800, prepared: 5000), connected: true),
        'Preparing 4,800 of 4,800',
      );
    });

    test('preparing or sending and not connected: the paused line', () {
      for (final state in ['preparing', 'sending']) {
        expect(
          lineOf(run(state), connected: false, rows: {.allocated: 1}),
          'Paused: not connected to the server',
          reason: state,
        );
      }
    });

    test('no line for done, cancelled, or sending while connected', () {
      expect(lineOf(run('done'), connected: true), isNull);
      expect(lineOf(run('cancelled'), connected: true), isNull);
      expect(lineOf(run('sending'), connected: true), isNull);
      expect(lineOf(run('done'), connected: false), isNull);
      expect(lineOf(run('cancelled'), connected: false), isNull);
    });

    test('stopped at the limit: how many files were not uploaded', () {
      expect(
        lineOf(run('stopped_at_limit', notSent: 1), connected: true),
        'Not uploaded, over your storage limit: 1 file',
      );
      expect(
        lineOf(run('stopped_at_limit', notSent: 12345), connected: true),
        'Not uploaded, over your storage limit: 12,345 files',
      );
      expect(
        lineOf(run('stopped_at_limit', notSent: 12345), connected: false),
        'Not uploaded, over your storage limit: 12,345 files',
      );
    });

    test('a count not known yet is not shown as a number at the limit', () {
      expect(lineOf(run('stopped_at_limit'), connected: true), isNull);
    });

    test('a sending or done run with files refused at the limit shows the '
        'limit line', () {
      for (final state in ['sending', 'done']) {
        expect(
          lineOf(run(state, notSent: 1), connected: true),
          'Not uploaded, over your storage limit: 1 file',
          reason: state,
        );
      }
      expect(lineOf(run('done', notSent: 0), connected: true), isNull);
    });

    test('a preparing run does not show the limit line', () {
      for (final state in ['preparing']) {
        expect(
          lineOf(run(state, notSent: 3), connected: true),
          isNot(contains('storage limit')),
          reason: state,
        );
      }
    });

    test('a total not known yet is not shown as a number', () {
      expect(lineOf(run('preparing', found: null), connected: true), isNull);
    });

    group('waiting for its folder', () {
      UploadRun folderRun({
        int? found = 400,
        int? prepared = 300,
        int? leftOut,
        int? alreadyOnServer,
      }) => UploadRun(
        runId: 'r-1',
        localBindingId: 'bind',
        kind: 'folder',
        label: 'Music',
        rootPath: null,
        autoImport: false,
        state: 'needs_folder',
        filesFound: found,
        bytesFound: null,
        filesPrepared: prepared,
        alreadyOnServer: alreadyOnServer,
        leftOut: leftOut,
        notSentLimit: null,
        createdAt: 0,
        updatedAt: 0,
      );

      // The run's summary as the page builds it: its rows' counts and, when
      // [tallies] is given, its batches with the server's tallies (null: a
      // batch whose tally is not known).
      UploadRunSummary summaryOf(
        UploadRun r,
        Map<UploadItemState, int> rows, {
        List<UploadTally?>? tallies,
      }) {
        final batches = [
          for (final (i, t) in (tallies ?? const <UploadTally?>[]).indexed)
            _batch('b$i', t),
        ];
        return UploadsOverview.of(
          availability: UploadsAvailability.available,
          runs: [r],
          runCounts: {r.runId: rows},
          batches: {for (final b in batches) b.batchUuid: b},
          tallyReads: tallies == null
              ? null
              : UploadTallyReads(
                  batchRuns: {for (final b in batches) b.batchUuid: r.runId},
                  selfCancelled: const {},
                  batchesRead: {for (final b in batches) b.batchUuid},
                ),
        ).runs.single;
      }

      String? folderLine(
        UploadRun r,
        Map<UploadItemState, int> rows, {
        List<UploadTally?>? tallies,
        bool connected = true,
      }) => runLine(summaryOf(r, rows, tallies: tallies), connected: connected);

      test('counts the files waiting for bytes and those not prepared yet', () {
        expect(
          folderLine(run('needs_folder', found: 1300, prepared: 100), {
            .allocated: 40,
          }),
          'Choose the folder again to continue (1,240 files left)',
        );
        expect(
          folderLine(run('needs_folder', found: 10, prepared: 10), {
            .allocated: 1,
          }),
          'Choose the folder again to continue (1 file left)',
        );
        expect(
          folderLine(run('needs_folder', found: 3, prepared: 2), const {}),
          'Choose the folder again to continue (1 file left)',
        );
      });

      test('files held beyond the stored prepared count are not counted '
          'twice', () {
        // Killed while preparing: the stored count lags the rows already
        // stored (325 rows, 300 waiting for bytes, 75 files never reached).
        expect(
          folderLine(run('needs_folder', found: 400, prepared: 300), {
            .allocated: 300,
            .imported: 25,
          }),
          'Choose the folder again to continue (375 files left)',
        );
        // The counts agree: 20 imported, 130 waiting, 250 never prepared.
        expect(
          folderLine(run('needs_folder', found: 400, prepared: 150), {
            .allocated: 130,
            .imported: 20,
          }),
          'Choose the folder again to continue (380 files left)',
        );
      });

      test('no count when the files found are unknown or none is left', () {
        expect(
          folderLine(run('needs_folder', found: null, prepared: null), {
            .allocated: 7,
          }),
          'Choose the folder again to continue',
        );
        expect(
          folderLine(run('needs_folder', found: 4, prepared: 4), const {}),
          'Choose the folder again to continue',
        );
      });

      test('no batch of the run read yet: the files left are this device\'s '
          'rows, not a tally of nothing', () {
        expect(
          folderLine(folderRun(), {
            .allocated: 296,
            .transferring: 4,
          }, tallies: const []),
          'Choose the folder again to continue (400 files left)',
        );
      });

      test('found, nothing prepared: every file is left', () {
        expect(
          folderLine(folderRun(prepared: null), const {}, tallies: const []),
          'Choose the folder again to continue (400 files left)',
        );
      });

      test('partly prepared, nothing imported: the files queued and those '
          'not prepared', () {
        expect(
          folderLine(
            folderRun(),
            {.allocating: 100, .allocated: 200},
            tallies: [_tally(queued: 200)],
          ),
          'Choose the folder again to continue (400 files left)',
        );
      });

      test('with 4 imported and 296 waiting for bytes on the server and stale '
          'local rows, the line reads 396 files left', () {
        // Killed while 4 files were sent: the server imported them, their
        // rows here still read as transferring.
        final r = folderRun();
        const rows = {..._unsentRows, UploadItemState.transferring: 4};
        final tallies = [_tally(imported: 4, queued: 196)];
        expect(
          summaryOf(r, rows, tallies: tallies).tallyLine,
          '400 files · 4 imported · 296 queued',
        );
        expect(
          folderLine(r, rows, tallies: tallies),
          'Choose the folder again to continue (396 files left)',
        );
      });

      test('all prepared, some imported: only the files still queued', () {
        expect(
          folderLine(
            folderRun(prepared: 400),
            {.allocated: 250, .imported: 150},
            tallies: [_tally(queued: 250, imported: 150)],
          ),
          'Choose the folder again to continue (250 files left)',
        );
      });

      test('files held for review, being checked or imported on the server '
          'are not left', () {
        expect(
          folderLine(
            folderRun(prepared: 400),
            {.allocated: 250, .imported: 150},
            tallies: [
              _tally(
                queued: 250,
                imported: 115,
                needReview: 20,
                importing: 10,
                waitingToCheck: 5,
              ),
            ],
          ),
          'Choose the folder again to continue (250 files left)',
        );
      });

      test('files the server received in part need the folder again', () {
        expect(
          folderLine(
            folderRun(prepared: 400),
            {.allocated: 246, .transferring: 4, .imported: 150},
            tallies: [_tally(queued: 246, uploading: 4, imported: 150)],
          ),
          'Choose the folder again to continue (250 files left)',
        );
      });

      test('cancelled files are not left, also when only the server says '
          'so', () {
        expect(
          folderLine(
            folderRun(prepared: 400),
            {.allocated: 200, .cancelled: 50, .imported: 150},
            tallies: [_tally(queued: 200, cancelled: 50, imported: 150)],
          ),
          'Choose the folder again to continue (200 files left)',
        );
        expect(
          folderLine(
            folderRun(prepared: 400),
            {.allocated: 250, .imported: 150},
            tallies: [_tally(queued: 200, cancelled: 50, imported: 150)],
          ),
          'Choose the folder again to continue (200 files left)',
        );
      });

      test('files left out or already in the library are not left', () {
        expect(
          folderLine(
            folderRun(prepared: 400, leftOut: 10, alreadyOnServer: 20),
            {.allocated: 370},
            tallies: [_tally(queued: 370)],
          ),
          'Choose the folder again to continue (370 files left)',
        );
      });

      test('a resumed run killed again during its recount counts no file '
          'twice', () {
        // The recount had reached 120 of the 300 files the run holds.
        expect(
          folderLine(
            folderRun(prepared: 120, leftOut: 4),
            {.allocated: 296},
            tallies: [_tally(queued: 296)],
          ),
          'Choose the folder again to continue (396 files left)',
        );
      });

      test('a tally not known yet: the rows here count the files that wait '
          'for bytes', () {
        final r = folderRun();
        const rows = {..._unsentRows, UploadItemState.imported: 4};
        final tallies = [_tally(imported: 4, queued: 196), null];
        expect(summaryOf(r, rows, tallies: tallies).tallyLine, isNull);
        expect(
          folderLine(r, rows, tallies: tallies),
          'Choose the folder again to continue (396 files left)',
        );
      });

      test('no number when the files found are unknown or none is left, and '
          'the singular for one', () {
        expect(
          folderLine(
            folderRun(found: null),
            {.allocated: 7},
            tallies: [_tally(queued: 7)],
          ),
          'Choose the folder again to continue',
        );
        expect(
          folderLine(folderRun(found: 10, prepared: 10), const {}),
          'Choose the folder again to continue',
        );
        expect(
          folderLine(folderRun(found: 10, prepared: 9), const {}),
          'Choose the folder again to continue (1 file left)',
        );
        expect(
          folderLine(run('needs_folder', found: 1300, prepared: 100), {
            .allocated: 40,
          }),
          'Choose the folder again to continue (1,240 files left)',
        );
      });

      test('the same line while not connected', () {
        expect(
          folderLine(run('needs_folder', found: 1300, prepared: 100), {
            .allocated: 40,
          }, connected: false),
          'Choose the folder again to continue (1,240 files left)',
        );
        final r = folderRun(prepared: 120, leftOut: 4);
        for (final connected in [true, false]) {
          expect(
            folderLine(
              r,
              {.allocated: 296},
              tallies: [_tally(queued: 296)],
              connected: connected,
            ),
            'Choose the folder again to continue (396 files left)',
            reason: 'connected: $connected',
          );
        }
      });
    });
  });

  test('formatCount puts one comma per three digits', () {
    expect(formatCount(0), '0');
    expect(formatCount(999), '999');
    expect(formatCount(1000), '1,000');
    expect(formatCount(5012), '5,012');
    expect(formatCount(1234567), '1,234,567');
  });

  test('retryFailedImportsText says how many files were sent again', () {
    expect(retryFailedImportsText(0), 'No failed import could be sent again.');
    expect(retryFailedImportsText(1), '1 file was sent to be imported again.');
    expect(
      retryFailedImportsText(1200),
      '1,200 files were sent to be imported again.',
    );
  });

  test('retryFailedImportsText also says how many files with edits were kept '
      'for review', () {
    expect(
      retryFailedImportsText(2, kept: 1),
      '2 files were sent to be imported again. 1 file you started editing '
      'was kept for review.',
    );
    expect(
      retryFailedImportsText(0, kept: 1200),
      'No failed import could be sent again. 1,200 files you started '
      'editing were kept for review.',
    );
  });

  group('a failed review action names its cause', () {
    ApiException refused(int status, String? code) => ApiException(
      status,
      code == null ? '{}' : '{"detail": {"error": "$code"}}',
    );

    test('not connected, in any of its three forms', () {
      for (final e in <Object>[
        NetworkException('down', attemptsMade: 1),
        const TokenWithheldException(),
        const BindingNotVerified(),
      ]) {
        expect(reviewActionFailedText(e), "Can't reach your server right now.");
      }
    });

    test('a 503 is the server being busy', () {
      expect(
        reviewActionFailedText(refused(503, 'database_busy')),
        'The server is busy. Try again in a moment.',
      );
    });

    test('a 507 is not called busy', () {
      expect(
        reviewActionFailedText(refused(507, 'insufficient_storage')),
        "The server doesn't have enough free space to import this file "
        'right now.',
      );
      expect(
        reviewActionFailedText(refused(507, null)),
        'Something went wrong. Try again.',
      );
    });

    test('a refusal code with a text reads that text', () {
      expect(
        reviewActionFailedText(refused(409, 'upload_review_version_conflict')),
        'This file changed on the server since you opened it. Check it and '
        'confirm again.',
      );
      expect(
        reviewActionFailedText(refused(409, 'tag_write_unsupported')),
        "This file type can't take written tags. Import without writing "
        'tags.',
      );
    });

    test('a code with no text, and an unknown error, read the catch-all', () {
      expect(
        reviewActionFailedText(refused(500, 'something_new')),
        'Something went wrong. Try again.',
      );
      expect(
        reviewActionFailedText(refused(409, 'upload_library_changed')),
        'Something went wrong. Try again.',
      );
      expect(
        reviewActionFailedText(Exception('boom')),
        'Something went wrong. Try again.',
      );
      expect(
        uploadDetailText(.reviewReady, errorCode: 'some_future_code'),
        "The import couldn't be finished. Try again.",
      );
    });

    test('reviewRefusalText answers null for what is not a refusal', () {
      expect(reviewRefusalText(null), isNull);
      expect(reviewRefusalText('upload_library_changed'), isNull);
      expect(reviewRefusalText('something_new'), isNull);
      expect(
        reviewRefusalText('operation_conflict'),
        'This import was already sent with other choices. Check the file '
        'and confirm again.',
      );
    });

    test('the review_ready detail reads as before', () {
      expect(uploadDetailText(.reviewReady), isNull);
      expect(
        uploadDetailText(.reviewReady, errorCode: 'something_new'),
        "The import couldn't be finished. Try again.",
      );
      expect(
        uploadDetailText(.reviewReady, errorCode: 'probe_timeout'),
        "The server couldn't check this file right now. Try again.",
      );
      expect(
        uploadDetailText(.reviewReady, errorCode: 'upload_library_changed'),
        startsWith('This file could not be imported:'),
      );
    });
  });

  group(
    'an import that met a permission refusal reads the server\'s sentence',
    () {
      const sentence =
          "The server doesn't have permission to read this music. The server's "
          'admin needs to fix it.';

      test('the app holds the server\'s sentence under the server\'s code', () {
        expect(libraryPermissionDeniedCode, 'permission_refused');
        expect(libraryPermissionText, sentence);
      });

      test('the review_ready line reads it, with and without an archive', () {
        expect(
          uploadDetailText(
            .reviewReady,
            errorCode: libraryPermissionDeniedCode,
          ),
          sentence,
        );
        expect(
          uploadDetailText(
            .reviewReady,
            errorCode: libraryPermissionDeniedCode,
            fromArchive: true,
          ),
          sentence,
        );
      });

      test('the review page reads it for a refused review action', () {
        expect(reviewRefusalText(libraryPermissionDeniedCode), sentence);
        expect(
          reviewActionFailedText(
            ApiException(409, '{"detail": {"error": "permission_refused"}}'),
          ),
          sentence,
        );
      });

      test(
        'a failed or rejected item reads it, with and without an archive',
        () {
          for (final state in ['failed', 'rejected']) {
            expect(
              uploadDetailText(
                .of(state),
                errorCode: libraryPermissionDeniedCode,
              ),
              sentence,
              reason: state,
            );
            expect(
              uploadDetailText(
                .of(state),
                errorCode: libraryPermissionDeniedCode,
                fromArchive: true,
              ),
              sentence,
              reason: state,
            );
          }
        },
      );

      test('it never says Try again and shows no code', () {
        expect(libraryPermissionText, isNot(contains('Try again')));
        expect(libraryPermissionText, isNot(contains('permission_refused')));
      });
    },
  );

  _knownFileReasonTests();

  group('folder notices', () {
    test('no audio files names the folder', () {
      expect(noAudioFilesText('Music'), 'No audio files in Music.');
    });

    test('no audio files says how many archives are not included', () {
      expect(
        noAudioFilesText('Music', archives: 1),
        'No audio files in Music. 1 archive is not included.',
      );
      expect(
        noAudioFilesText('Music', archives: 2),
        'No audio files in Music. 2 archives are not included.',
      );
      expect(archivesNotIncludedText(1000), '1,000 archives are not included.');
    });

    test('an unreadable folder names the folder', () {
      expect(
        folderUnreadableText('Music'),
        "The folder Music couldn't be read.",
      );
    });

    test('more left-out files, singular and plural with a thousands comma', () {
      expect(moreLeftOutText(1), 'and 1 more file');
      expect(moreLeftOutText(5), 'and 5 more files');
      expect(moreLeftOutText(1500), 'and 1,500 more files');
    });
  });
}

void _knownFileReasonTests() {
  group('left-out reasons of files the server already knows', () {
    test('a file that waits on the server is uploaded and not imported', () {
      expect(
        leftOutReasonText(LeftOutReason.waitingOnServer),
        'This file is already uploaded but not imported yet.',
      );
    });

    test('a file refused before is told with the reason of its code', () {
      for (final (code, text) in [
        ('upload_archive_encrypted', 'The ZIP archive is password-protected.'),
        ('upload_archive_corrupt', 'The ZIP archive is damaged.'),
        (
          'upload_unsupported_audio',
          "The server doesn't accept this audio format.",
        ),
        (null, "The upload couldn't be completed."),
      ]) {
        expect(
          leftOutReasonText(LeftOutReason.failedBefore, errorCode: code),
          text,
          reason: '$code',
        );
      }
    });

    test('files sent with an earlier upload are counted as continuing it', () {
      expect(continuedUploadText(1), '1 file continues an earlier upload.');
      expect(
        continuedUploadText(1500),
        '1,500 files continue an earlier upload.',
      );
      expect(
        leftOutReasonText(LeftOutReason.sentWithEarlierUpload),
        '1 file continues an earlier upload.',
      );
    });
  });
}
