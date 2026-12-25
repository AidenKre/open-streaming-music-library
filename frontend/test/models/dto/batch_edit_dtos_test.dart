import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/dto/batch_edit_dtos.dart';

Map<String, Object?> _track({int revision = 8, bool written = true}) => {
  'uuid_id': 'uuid-1',
  'revision': revision,
  'master_written': written,
};

Map<String, Object?> _result(List<Object?> tracks) => {
  'batch_id': 'batch-1',
  'tracks': tracks,
};

const _running = <String, Object?>{
  'status': 'running',
  'track_count': 4,
  'tracks_prepared': 1,
};

final _saved = <String, Object?>{
  'status': 'saved',
  'files_pending': 2,
  'result': _result([_track()]),
};

BatchEditAnswer _answer(Map<String, Object?> json) =>
    batchEditAnswerFromJson(json, batchId: 'batch-1');

final _unreadable = throwsA(isA<FormatException>());

/// [read] takes [answer], and refuses it without any one of its fields or with
/// a text in its place.
void _needsEachField(
  Map<String, Object?> answer,
  Object? Function(Map<String, Object?> json) read,
) {
  read(answer);
  for (final field in answer.keys) {
    expect(
      () => read({...answer}..remove(field)),
      _unreadable,
      reason: 'without $field',
    );
    expect(
      () => read({...answer, field: const <String>[]}),
      _unreadable,
      reason: 'wrong $field',
    );
  }
}

void _neededFieldTests() {
  test('an answer about a batch without a needed field, or with one of '
      'another type, cannot be read', () {
    _needsEachField(_track(), (track) => _answer(_result([track])));
    _needsEachField(_running, batchEditStatusFromJson);
    _needsEachField(_saved, batchEditStatusFromJson);
    _needsEachField(
      {'uuid_id': 'uuid-1', 'current_revision': 9},
      (track) => batchEditConflictsFromJson({
        'conflicts': [track],
      }),
    );
    _needsEachField({
      'artist_id': 3,
      'artist_name': 'Nonet',
    }, unexpectedMergeFromJson);
    for (final read in <Object? Function()>[
      () => _answer(const {}),
      () => _answer(const {'batch_id': 'another batch'}),
      () => _answer(_result(['uuid-1'])),
      () => batchEditConflictsFromJson(const {'error': 'revision_conflict'}),
    ]) {
      expect(read, _unreadable);
    }
  });
}

void _readTests() {
  test('the answers about a batch give the revisions, the files not written '
      'and how far it is', () {
    expect(_answer(const {'batch_id': 'batch-1'}), const BatchEditRunning());
    expect(
      batchEditStatusFromJson(_running),
      const BatchEditRunning(progress: 0.25),
    );
    expect(
      batchEditStatusFromJson({
        ..._saved,
        'result': _result([
          {..._track(revision: 9, written: false), 'uuid_id': 'uuid-2'},
          _track(),
        ]),
      }),
      BatchEditSaved(
        revisions: const {'uuid-1': 8, 'uuid-2': 9},
        unwritten: const {'uuid-2'},
        filesLeft: 2,
      ),
    );
    expect(
      batchEditConflictsFromJson(const {
        'conflicts': [
          {'uuid_id': 'uuid-2', 'current_revision': 5},
          {'uuid_id': 'uuid-1', 'current_revision': 6},
        ],
      }),
      {'uuid-1': 6, 'uuid-2': 5},
    );
  });
}

void _refusedTests() {
  test('a refused batch needs the code of its error, and keeps a reason of any '
      'form', () {
    BatchEditStatus read(Map<String, Object?> json) =>
        batchEditStatusFromJson({'status': 'refused', ...json});
    expect(() => read(const {'detail': 'Track not found'}), _unreadable);
    expect(() => read(const {'status_code': '404'}), _unreadable);
    for (final (detail, message) in [
      ('Track not found', 'Track not found'),
      (const {'error': 'name_in_use', 'message': 'Taken.'}, 'Taken.'),
      (null, null),
    ]) {
      final status = read({'status_code': 409, 'detail': detail});
      final error = (status as BatchEditRefused).error;
      expect((error.statusCode, error.detailMessage), (409, message));
    }
  });
}

void main() {
  _refusedTests();
  _neededFieldTests();
  _readTests();
}
