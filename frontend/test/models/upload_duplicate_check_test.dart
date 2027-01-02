// An item's `duplicate_check` (the duplicate report), in the wire shape the
// server builds at read time (`backend/app/models/uploads.py`
// DuplicateCheckOut):
//   {version, status: complete|failed, no_duplicates_found,
//    exact|fingerprint: {subject_state, library_pending, library_failed,
//                        library_not_comparable} | null,
//    matches: [{subject_kind, track_uuid?, item_uuid?, kind, band, score?,
//               available, track: {...}?, staged_item: {...}?}]}
// Null means "not checked yet"; "none found" may be said only for a
// complete check with no matches and full coverage on the asked layers;
// anything else (pending/failed counts, unknown counts, a non-current
// subject, a failed or unreadable check) is partial. A malformed
// duplicate_check never makes the item itself unreadable.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/models/upload_duplicate_summary.dart';

import '../helpers/duplicate_check_fixtures.dart';

const _both = {DuplicateLayer.exact, DuplicateLayer.fingerprint};

DuplicateCheck _parse(Object? json) => DuplicateCheck.fromJson(json);

/// One match by exact audio, and one by sound against another upload.
Map<String, dynamic> _inLibrary() => libraryMatchJson('t-1');

Map<String, dynamic> _inUploads() =>
    stagedMatchJson('i-2', kind: 'fingerprint', band: 'strong', score: 0.93);

void main() {
  _onTheItemTests();
  _coverageTests();
  _matchTests();
  _malformedMatchTests();
  _unknownSubjectTests();
  _quickCheckTests();
}

void _onTheItemTests() {
  group('on the item', () {
    test('null means not checked yet', () {
      expect(reviewItem('i-1').duplicateCheck, isNull);
    });

    test('an empty complete report is a report, not null', () {
      final check = reviewItem(
        'i-1',
        check: duplicateCheckJson(),
      ).duplicateCheck;

      expect(check, isNotNull);
      expect(check!.isReadable, isTrue);
      expect(check.matches, isEmpty);
      expect(check.noDuplicatesFound(layers: _both), isTrue);
    });

    test('a malformed report does not make the item unreadable', () {
      for (final bad in <Object?>[
        'none',
        <Object?>[],
        {'version': 1, 'status': 'complete', 'matches': 'x'},
        duplicateCheckJson(
          matches: [
            {'subject_kind': 'library_track', 'kind': 'exact'},
          ],
        ),
      ]) {
        final item = reviewItem('i-1', check: bad);
        final check = item.duplicateCheck;
        expect(check, isNotNull, reason: '$bad');
        expect(check!.isReadable, isFalse, reason: '$bad');
        expect(check.noDuplicatesFound(layers: _both), isFalse, reason: '$bad');
        expect(item.filename, 'i-1.flac');
      }
    });
  });
}

void _coverageTests() {
  group('coverage: empty vs partial', () {
    test('full coverage and no matches: none found', () {
      final check = _parse(duplicateCheckJson());

      expect(check.status, 'complete');
      expect(check.noDuplicatesFound(layers: _both), isTrue);
    });

    test('not-comparable library tracks are disclosed but do not block', () {
      final check = _parse(
        duplicateCheckJson(exact: coverageJson(notComparable: 3)),
      );

      expect(check.exact.libraryNotComparable, 3);
      expect(check.noDuplicatesFound(layers: _both), isTrue);
    });

    test('pending library tracks make it partial', () {
      final check = _parse(
        duplicateCheckJson(fingerprint: coverageJson(pending: 2)),
      );

      expect(check.matches, isEmpty);
      expect(check.noDuplicatesFound(layers: _both), isFalse);
      expect(check.noDuplicatesFound(layers: {DuplicateLayer.exact}), isTrue);
      expect(check.fingerprint.isComplete, isFalse);
    });

    test('failed library tracks make it partial', () {
      final check = _parse(duplicateCheckJson(exact: coverageJson(failed: 1)));

      expect(check.noDuplicatesFound(layers: {DuplicateLayer.exact}), isFalse);
    });

    test('a subject that is not current on a layer makes it partial', () {
      final check = _parse(
        duplicateCheckJson(fingerprint: coverageJson(subject: 'unavailable')),
      );

      expect(check.fingerprint.subjectState, 'unavailable');
      expect(check.noDuplicatesFound(layers: _both), isFalse);
      expect(check.noDuplicatesFound(layers: {DuplicateLayer.exact}), isTrue);
    });

    test('a missing or wrong-typed count is unknown (null), never zero', () {
      final Map<String, dynamic> layer = coverageJson()
        ..remove('library_pending')
        ..['library_failed'] = '0';
      final check = _parse(duplicateCheckJson(exact: layer));

      expect(check.exact.libraryPending, isNull);
      expect(check.exact.libraryFailed, isNull);
      expect(check.noDuplicatesFound(layers: {DuplicateLayer.exact}), isFalse);
    });

    test('a null layer (failed check) is unknown: never "none found"', () {
      final check = _parse({...duplicateCheckJson(), 'fingerprint': null});

      expect(check.fingerprint.subjectState, isNull);
      expect(check.noDuplicatesFound(layers: _both), isFalse);
      expect(check.noDuplicatesFound(layers: {DuplicateLayer.exact}), isTrue);
    });

    test('a failed check is never "none found", whatever else it says', () {
      final check = _parse(duplicateCheckJson(status: 'failed'));

      expect(check.status, 'failed');
      expect(check.isReadable, isTrue);
      expect(check.noDuplicatesFound(layers: {DuplicateLayer.exact}), isFalse);
    });

    test('a status the client does not know is not "none found"', () {
      final check = _parse(duplicateCheckJson(status: 'partial'));

      expect(check.noDuplicatesFound(layers: _both), isFalse);
    });

    test('any match means not "none found"', () {
      final check = _parse(duplicateCheckJson(matches: [_inUploads()]));

      expect(check.noDuplicatesFound(layers: {DuplicateLayer.exact}), isFalse);
    });

    test('asking about no layer is a usage error', () {
      expect(
        () => _parse(duplicateCheckJson()).noDuplicatesFound(layers: {}),
        throwsArgumentError,
      );
    });
  });
}

void _matchTests() {
  group('matches', () {
    test('a library match carries the track summary', () {
      final match = _parse(
        duplicateCheckJson(
          matches: [
            libraryMatchJson(
              't-1',
              title: 'Song',
              artist: 'Band',
              album: 'Record',
              codec: 'mp3',
              bitrateKbps: 320.0,
              durationS: 201.5,
            ),
          ],
        ),
      ).matches.single;

      expect(match.kind, 'exact');
      expect(match.isExact, isTrue);
      expect(match.band, 'exact');
      expect(match.score, isNull);
      final subject = match.subject as LibraryTrackSubject;
      expect(subject.trackUuid, 't-1');
      expect(subject.available, isTrue);
      expect(subject.title, 'Song');
      expect(subject.artist, 'Band');
      expect(subject.album, 'Record');
      expect(subject.codec, 'mp3');
      expect(subject.bitrateKbps, 320.0);
      expect(subject.durationS, 201.5);
    });

    test('a staged match names the other item and its batch', () {
      final match = _parse(
        duplicateCheckJson(matches: [_inUploads()]),
      ).matches.single;

      expect(match.isExact, isFalse);
      expect(match.score, closeTo(0.93, 1e-9));
      final subject = match.subject as StagedItemSubject;
      expect(subject.itemUuid, 'i-2');
      expect(subject.available, isTrue);
      expect(subject.filename, 'other.flac');
      expect(subject.batchUuid, 'b-1');
      expect(subject.batchCreatedAt, 1000);
    });

    test('a gone track reads as unavailable with no summary', () {
      final match = _parse(
        duplicateCheckJson(
          matches: [libraryMatchJson('t-1', available: false)],
        ),
      ).matches.single;

      final subject = match.subject as LibraryTrackSubject;
      expect(subject.available, isFalse);
      expect(subject.title, isNull);
      expect(subject.durationS, isNull);
    });

    test('integer numbers are accepted where the server sends floats', () {
      final json = libraryMatchJson('t-1')
        ..['score'] = 1
        ..['track'] = {'bitrate_kbps': 320, 'duration_s': 200};
      final match = _parse(duplicateCheckJson(matches: [json])).matches.single;

      expect(match.score, 1.0);
      final subject = match.subject as LibraryTrackSubject;
      expect(subject.bitrateKbps, 320.0);
      expect(subject.durationS, 200.0);
    });

    test('matches are complete: more than five are all kept', () {
      final check = _parse(
        duplicateCheckJson(
          matches: [for (var i = 0; i < 12; i++) _inUploads()],
        ),
      );

      expect(check.matches, hasLength(12));
    });
  });
}

void _malformedMatchTests() {
  group('matches', () {
    test('malformed matches make the whole check unreadable', () {
      for (final bad in <Object?>[
        'x',
        _inUploads()..remove('subject_kind'),
        _inUploads()..remove('kind'),
        _inUploads()..['score'] = 'high',
        _inLibrary()..['track_uuid'] = null,
        _inUploads()..['item_uuid'] = null,
        _inLibrary()..['track'] = 'summary',
      ]) {
        final check = _parse({
          ...duplicateCheckJson(),
          'matches': [bad],
        });
        expect(check.isReadable, isFalse, reason: '$bad');
        expect(check.noDuplicatesFound(layers: _both), isFalse, reason: '$bad');
      }
      expect(
        _parse({...duplicateCheckJson(), 'matches': 'none'}).isReadable,
        isFalse,
      );
      expect(
        _parse(duplicateCheckJson()..remove('matches')).isReadable,
        isFalse,
      );
      expect(_parse('report').isReadable, isFalse);
    });

    test('unknown fields in the report and its parts are ignored', () {
      final match = _inLibrary()..['explain'] = {'x': 1};
      final check = _parse({
        ...duplicateCheckJson(matches: [match]),
        'checked_at': 123,
      });

      expect(check.isReadable, isTrue);
      expect(check.matches, hasLength(1));
    });
  });
}

void _unknownSubjectTests() {
  group('a match of a subject kind the app does not know', () {
    test('makes the answer unreadable, and neither the banners nor the '
        'summary say there was no match', () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [_inLibrary()..['subject_kind'] = 'remote_track'],
        ),
      );
      const couldNot = "The duplicate check couldn't run for this file";

      expect(item.duplicateCheck!.isReadable, isFalse);
      expect(DuplicateBanners.of(item).coverage, couldNot);
      expect(
        DuplicateSummary.of([item]).line,
        "The duplicate check couldn't run for 1 file",
      );
    });
  });
}

void _quickCheckTests() {
  group('a fast item whose library counts are not known yet', () {
    // The server answers a quick check with null library counts and a
    // fingerprint layer that did not run; the page says what was compared,
    // never "No duplicates found".
    test('reads as a partial check, not as no duplicates', () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          exact: coverageJson(pending: null, failed: null, notComparable: null),
          fingerprint: coverageJson(
            subject: 'not_run',
            pending: null,
            failed: null,
            notComparable: null,
          ),
        ),
      );

      expect(
        DuplicateBanners.of(item).coverage,
        'No matches among what could be compared',
      );
      final summary = DuplicateSummary.of([item]);
      expect(summary.line, 'No matches among what could be compared');
      expect(
        summary.footnotes,
        contains('Part of your library could not be compared'),
      );
      expect(summary.line, isNot('No duplicates found'));
    });
  });
}
