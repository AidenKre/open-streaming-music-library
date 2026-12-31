// What the sentences about an upload tell the person to do, and that each one
// is true of what happened to the file.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/upload_zip_children.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart' show uploadRun;
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart' show overviewOfIntents;
import '../../helpers/zip_children_load_all.dart';

const _atLimit =
    'This upload would take your library past its storage limit. Delete '
    "tracks or ask the server's admin to raise the limit, then add the files "
    'again.';

UploadRow _row(
  String state, {
  String name = 'song.flac',
  String? code,
  UploadsAvailability availability = .available,
}) => overviewOfIntents(
  intents: [
    intentRecord(
      'i',
      state: state,
      displayName: name,
      lastErrorCode: code,
      transferOperationUuid: 'sent',
    ),
  ],
  availability: availability,
).rows.single;

Map<String, dynamic> _failedChild(String uuid, String code) => {
  ...itemJson(
    uuid,
    state: 'failed',
    filename: '$uuid.flac',
    error: {'code': code},
  ),
  'parent_item_uuid': 'zip',
};

void _waitingTests() {
  group('a file on its way', () {
    test('that another device holds names that device and the step for when '
        'it no longer has the file', () {
      expect(
        _row('on_other_device').detailText,
        'This file is sent from the device it was added on. If that device '
        'no longer has it, cancel it here and add it again.',
      );
    });

    test('that was confirmed waits for the server, online and offline', () {
      for (final a in <UploadsAvailability>[.available, .offline]) {
        expect(
          _row('review_submitted', availability: a).statusText,
          'Waiting for the server',
          reason: '$a',
        );
      }
    });

    test('that was not added after all says that the app was closed, unless '
        'the upload was cancelled', () {
      String? line(int found, int prepared, String state) => uploadRun(
        'r',
        kind: 'files',
        state: state,
        filesFound: found,
        filesPrepared: prepared,
        queued: prepared,
      ).notAddedLine;
      expect(
        line(300, 100, 'sending'),
        '200 files were not added because the app was closed. Add them again.',
      );
      expect(
        line(2, 1, 'done'),
        '1 file was not added because the app was closed. Add it again.',
      );
      expect(line(300, 100, 'cancelled'), '200 files were not added.');
      expect(line(2, 1, 'cancelled'), '1 file was not added.');
    });
  });
}

void _refusedTests() {
  group('a refused file', () {
    test('over the storage limit says to add the files again, whatever its '
        'name', () {
      for (final name in ['Album.zip', 'Song.flac']) {
        expect(
          _row('failed', name: name, code: 'storage_limit_exceeded').detailText,
          _atLimit,
          reason: name,
        );
      }
      expect(
        overLimitAdviceText(
          uploadRun('r', state: 'stopped_at_limit', notSentLimit: 2),
        ),
        _atLimit,
      );
    });

    test('of an archive says neither Try again nor that it is an archive at '
        'the storage limit', () async {
      final api = FakeUploadsApi()
        ..onListItems = (batch, after) async => UploadItemPage.fromJson({
          'items': [
            _failedChild('a', 'probe_timeout'),
            _failedChild('b', 'storage_limit_exceeded'),
          ],
          'next_after': null,
        });
      final list = await UploadZipChildren(api).loadAll('b-1', 'zip');
      expect(
        [for (final c in list.children) c.detailText],
        ["The server couldn't check this file in time.", _atLimit],
      );
    });

    test('for a track added meanwhile does not speak of a review', () {
      expect(
        uploadDetailText(.duplicateConflict),
        'A matching track was added to your library before this file was '
        'imported.',
      );
    });
  });
}

void _duplicateTests() {
  group('a file closed as a duplicate', () {
    String? line(int n) => tallyText(
      total: n,
      tally: UploadTally(
        imported: n,
        skipped: n,
        needReview: n,
        failed: 0,
        waitingToCheck: 0,
        queued: 0,
        uploading: 0,
        importing: 0,
        cancelled: 0,
        expired: 0,
      ),
      needAttention: n,
    );

    test('reads as not imported, in its row and in the line with the number '
        'of files', () {
      expect(_row('duplicate').statusText, 'Not imported: a duplicate');
      expect(
        line(1),
        '1 file · 1 imported · 1 not imported: a duplicate · 1 needs review · '
        '1 needs attention',
      );
      expect(
        line(1200),
        '1,200 files · 1,200 imported · 1,200 not imported: duplicates · '
        '1,200 need review · 1,200 need attention',
      );
    });
  });
}

void main() {
  _waitingTests();
  _refusedTests();
  _duplicateTests();
}
