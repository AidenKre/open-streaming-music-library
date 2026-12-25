import 'package:frontend/models/upload_duplicate_banners.dart';

/// What the user can answer about a possible duplicate.
enum DuplicateAnswer {
  /// Nothing is imported: the track in the library stands for the file.
  useExistingTrack('Use existing track'),
  importAsSeparateTrack('Import as separate track'),
  importBoth('Import both'),
  cancelFile('Cancel this file'),
  dontImport("Don't import"),

  /// The server checks the file again.
  backToReview('Back to review');

  const DuplicateAnswer(this.label);

  final String label;
}

/// What the import of a file does with the same audio in [group], once the user
/// has chosen to import it.
String duplicateChosenText(DuplicateGroup group) => switch (group) {
  DuplicateGroup.library => 'It will be imported as a separate track.',
  DuplicateGroup.staged => 'Both files will be imported.',
};
