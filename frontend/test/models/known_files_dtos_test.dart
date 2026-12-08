// The server's answer about files it already knows: each status is read, an
// entry with a status the app does not know is dropped, and the hand-built
// answers have the keys the server's tests list.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/known_files_dtos.dart';

import '../helpers/answer_keys.dart';

const _shaA =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
const _shaB =
    'cb7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
const _shaC =
    'db7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
const _shaD =
    'eb7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

/// An entry exactly as the server's `KnownFileOut` serializes it.
Map<String, dynamic> _entry(
  String sha,
  String status, {
  String? trackUuid,
  String? itemUuid,
  String? state,
  String? errorCode,
}) => {
  'sha256': sha,
  'byte_length': 3,
  'status': status,
  'track_uuid': trackUuid,
  'item_uuid': itemUuid,
  'state': state,
  'error_code': errorCode,
};

void main() {
  test('each status is read, with the fields that belong to it', () {
    final answer = {
      'known': [
        _entry(_shaA, 'in_library', trackUuid: 'track-1'),
        _entry(_shaB, 'waiting', itemUuid: 'item-1', state: 'allocated'),
        _entry(
          _shaC,
          'failed_before',
          itemUuid: 'item-2',
          state: 'failed',
          errorCode: 'upload_corrupt',
        ),
      ],
    };
    expectAnswerKeys('KnownFilesOut', answer);
    for (final entry in answer['known']!) {
      expectAnswerKeys('KnownFileOut', entry);
    }

    final known = KnownFiles.fromJson(answer).known;

    expect(known.map((f) => f.status), [
      KnownFileStatus.inLibrary,
      KnownFileStatus.waiting,
      KnownFileStatus.failedBefore,
    ]);
    expect(known[0].sha256, _shaA);
    expect(known[0].byteLength, 3);
    expect(known[0].trackUuid, 'track-1');
    expect(known[0].itemUuid, isNull);
    expect(known[1].itemUuid, 'item-1');
    expect(known[1].state, 'allocated');
    expect(known[1].errorCode, isNull);
    expect(known[2].errorCode, 'upload_corrupt');
  });

  test('an entry whose status the app does not know is dropped', () {
    final known = KnownFiles.fromJson({
      'known': [
        _entry(_shaA, 'in_library'),
        _entry(_shaD, 'quarantined'),
        _entry(_shaB, 'waiting'),
      ],
    }).known;

    expect(known.map((f) => f.sha256), [_shaA, _shaB]);
  });

  test('an empty answer holds no file', () {
    expect(KnownFiles.fromJson({'known': <Object?>[]}).known, isEmpty);
  });

  test('a query is sent with the server\'s names', () {
    expect(const KnownFileQuery(_shaA, 3).toJson(), {
      'sha256': _shaA,
      'byte_length': 3,
    });
  });
}
