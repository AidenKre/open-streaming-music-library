import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/upload_duplicate_answer.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/models/upload_review_text.dart';
import 'package:frontend/services/library_tools_pages.dart';

void main() {
  _reviewTextTests();
  _duplicateTextTests();
  _headTextTests();
}

void _headTextTests() {
  test('the line under the title reads the status on from the place of the '
      'file', () {
    expect(
      [
        reviewHeadText('File 1 of 1', 'Ready for review'),
        reviewHeadText('File 2 of 3', 'Needs a decision'),
      ],
      ['File 1 of 1 ready for review', 'File 2 of 3 needs a decision'],
    );
  });
}

void _reviewTextTests() {
  test('the place of a file counts from one, with grouped digits', () {
    expect(reviewPositionText(0, 3), 'File 1 of 3');
    expect(reviewPositionText(1233, 12000), 'File 1,234 of 12,000');
  });

  test('a failed load says its reason before what the server said', () {
    expect(
      [
        for (final reason in LibraryToolsUnreachable.values)
          reviewLoadFailedText(reason, refusal: 'Locked.'),
        reviewLoadFailedText(null, refusal: 'Locked.'),
        reviewLoadFailedText(null),
      ],
      [
        'The files to review need a connection.',
        'The files to review are not available: a different server answers at '
            'this address.',
        'The files to review are not available: you are signed out.',
        'Locked.',
        "Couldn't load the files to review.",
      ],
    );
  });

  test('an import that was not sent says why, as one sentence each', () {
    expect(notImportedText('Offline'), 'Offline. Nothing was imported.');
    expect(notImportedText('Offline.'), 'Offline. Nothing was imported.');
  });

  test('a file was imported, or was in the library already', () {
    expect(
      reviewOutcomeText('a.flac', isInLibrary: false),
      '“a.flac” was imported',
    );
    expect(
      reviewOutcomeText('a.flac', isInLibrary: true),
      '“a.flac” is already in your library',
    );
  });

  test('writing the tags says whether the file can take them, or that it is '
      'not known', () {
    expect(
      [
        for (final isSupported in [true, false, null])
          tagWritingText(isSupported: isSupported),
      ],
      [
        'Your original file is never changed.',
        "This file type can't take written tags.",
        "It isn't known yet whether this file can take written tags. The "
            'server checks when you import.',
      ],
    );
  });
}

void _duplicateTextTests() {
  test('an answer to import says what the import will do', () {
    expect(
      duplicateChosenText(DuplicateGroup.library),
      'It will be imported as a separate track.',
    );
    expect(
      duplicateChosenText(DuplicateGroup.staged),
      'Both files will be imported.',
    );
    expect(DuplicateAnswer.importBoth.label, 'Import both');
  });
}
