import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/metadata_edit.dart';

void main() {
  _changesFromTests();
  _blankTextTests();
  _yearAndDateTests();
  _shortYearTests();
  group('MetadataEdit', () {
    test('empty has no touched fields', () {
      const e = MetadataEdit.empty();
      expect(e.isEmpty, isTrue);
      expect(e.touched, isEmpty);
    });

    test('set marks a field touched and stores the value', () {
      final e = const MetadataEdit.empty().set('title', 'New');
      expect(e.isTouched('title'), isTrue);
      expect(e.effective('title', 'Old'), 'New');
      expect(e.isNotEmpty, isTrue);
    });

    test('untouched field falls back to the current value', () {
      const e = MetadataEdit.empty();
      expect(e.isTouched('artist'), isFalse);
      expect(e.effective('artist', 'Current'), 'Current');
    });

    test(
      'explicit null is a clear — touched but null, distinct from untouched',
      () {
        final e = const MetadataEdit.empty().set('album', null);
        expect(e.isTouched('album'), isTrue);
        expect(e.effective('album', 'Old'), isNull);
        expect(e.toPayload(), {'album': null});
      },
    );

    test('clearTouched reverts a field to untouched', () {
      final e = const MetadataEdit.empty().set('genre', 'Rock');
      final reverted = e.clearTouched('genre');
      expect(reverted.isTouched('genre'), isFalse);
      expect(reverted.effective('genre', 'Jazz'), 'Jazz');
    });

    test(
      'toPayload contains only touched fields, including explicit clears',
      () {
        final e = const MetadataEdit.empty()
            .set('title', 'T')
            .set('artist', null);
        expect(e.toPayload(), {'title': 'T', 'artist': null});
      },
    );

    test('value equality by touched set and values', () {
      final a = const MetadataEdit.empty().set('title', 'X');
      final b = const MetadataEdit.empty().set('title', 'X');
      final c = const MetadataEdit.empty().set('title', 'Y');
      expect(a, equals(b));
      expect(a, isNot(equals(c)));
    });

    test('EditWriteMode wire values', () {
      expect(EditWriteMode.dbOnly.wire, 'db_only');
      expect(EditWriteMode.dbAndMaster.wire, 'db_and_master');
    });
  });
}

void _changesFromTests() {
  test('a value that is stored already is no change; clearing one that is '
      'stored is', () {
    final edit = const MetadataEdit.empty()
        .set('title', 'Old')
        .set('artist', null)
        .set('album', '')
        .set('genre', null)
        .set('year', 2001);
    expect(
      edit.changesFrom({
        'title': 'Old',
        'artist': null,
        'genre': 'Jazz',
        'year': 1999,
      }).toPayload(),
      {'genre': null, 'year': 2001},
    );
  });
}

void _blankTextTests() {
  test('a text of only white space is submitted as a clear, and beside a typed '
      'year a blank date becomes that year', () {
    final edit = const MetadataEdit.empty()
        .set('title', '  \t ')
        .set('genre', ' Rock ')
        .set('date', ' ')
        .set('year', 2001);

    expect(edit.submitted.toPayload(), {
      'title': null,
      'genre': ' Rock ',
      'date': '2001',
      'year': 2001,
    });
  });
}

void _yearAndDateTests() {
  test('the date sets the year to its first four digits, a year alone becomes '
      'the date, and other fields stay as they are', () {
    final saved = <Map<String, Object?>, Map<String, Object?>>{
      {'date': '1999-05-01'}: {'date': '1999-05-01', 'year': 1999},
      {'date': '20210601'}: {'date': '20210601', 'year': 2021},
      {'date': ' 1999'}: {'date': ' 1999', 'year': 1999},
      {'date': 'May 1999'}: {'date': 'May 1999', 'year': null},
      {'date': '199'}: {'date': '199', 'year': null},
      {'date': '0000-01-01'}: {'date': '0000-01-01', 'year': null},
      {'date': null}: {'date': null, 'year': null},
      {'year': 1999}: {'year': 1999, 'date': '1999'},
      {'year': null}: {'year': null, 'date': null},
      {'year': 1980, 'date': '1999-05-01'}: {
        'year': 1999,
        'date': '1999-05-01',
      },
      {'title': '1999', 'genre': null}: {'title': '1999', 'genre': null},
    };
    for (final MapEntry(key: fields, value: expected) in saved.entries) {
      expect(withYearAndDate(fields), expected, reason: '$fields');
    }
  });

  test('a submitted edit gives an emptied date the typed year, which is then '
      'saved; every other date stays as it was typed', () {
    final cases = [
      (
        typed: {'year': 2001, 'date': null},
        submitted: {'year': 2001, 'date': '2001'},
        savedYear: 2001,
      ),
      (
        typed: {'date': null, 'year': 800},
        submitted: {'date': '0800', 'year': 800},
        savedYear: 800,
      ),
      (
        typed: {'year': null, 'date': null},
        submitted: {'year': null, 'date': null},
        savedYear: null,
      ),
      (typed: {'date': null}, submitted: {'date': null}, savedYear: null),
      (
        typed: {'date': '1999-05-01'},
        submitted: {'date': '1999-05-01'},
        savedYear: 1999,
      ),
      (
        typed: {'year': 2001, 'date': '1999-05-01'},
        submitted: {'year': 2001, 'date': '1999-05-01'},
        savedYear: 1999,
      ),
      (typed: {'year': 2001}, submitted: {'year': 2001}, savedYear: 2001),
    ];
    for (final (:typed, :submitted, :savedYear) in cases) {
      final edit = typed.entries.fold(
        const MetadataEdit.empty(),
        (edit, field) => edit.set(field.key, field.value),
      );
      final payload = edit.submitted.toPayload();
      expect(payload, submitted, reason: '$typed');
      expect(withYearAndDate(payload)['year'], savedYear, reason: '$typed');
    }
  });
}

void _shortYearTests() {
  test('a year before 1000 becomes a date of four digits and stays the same '
      'year when that date is read again; year 0 is no year', () {
    for (final (year, saved) in [
      (850, {'year': 850, 'date': '0850'}),
      (999, {'year': 999, 'date': '0999'}),
      (5, {'year': 5, 'date': '0005'}),
      (0, {'year': null, 'date': null}),
    ]) {
      final once = withYearAndDate({'year': year});
      expect(once, saved, reason: '$year');
      expect(withYearAndDate(once), saved, reason: '$year');
    }

    final emptied = const MetadataEdit.empty().set('year', 0).set('date', null);
    expect(emptied.submitted.toPayload(), {'year': 0, 'date': null});
  });
}
