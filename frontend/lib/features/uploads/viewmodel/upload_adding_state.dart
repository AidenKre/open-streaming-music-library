import 'package:frontend/models/app/value_equal.dart';

/// Adding files and folders.
class UploadAddingState extends ValueEqual {
  const UploadAddingState({
    required this.canAdd,
    required this.offReason,
    required this.offersAddFolder,
    required this.isAdding,
    required this.folderReadText,
    required this.question,
    required this.importWithoutReview,
  });

  final bool canAdd;

  /// Why nothing can be added now; null when it can, or while a file is being
  /// added.
  final String? offReason;
  final bool offersAddFolder;

  /// From the press until the upload is stored.
  final bool isAdding;

  /// The line while a folder is read, which can be stopped; null when none is.
  final String? folderReadText;
  final FolderQuestion? question;

  /// The switch of the page, and of [question].
  final bool importWithoutReview;

  @override
  List<Object?> get fields => [
    canAdd,
    offReason,
    offersAddFolder,
    isAdding,
    folderReadText,
    question,
    importWithoutReview,
  ];
}

/// A line about what a folder's upload leaves out. It is a problem where
/// something could not be read.
typedef FolderLine = ({String text, bool isProblem});

/// Whether to upload a folder that was read. Nothing is sent before the answer.
class FolderQuestion extends ValueEqual {
  FolderQuestion({
    required this.foundText,
    required List<FolderLine> leftOutLines,
    required this.anotherFolderText,
  }) : leftOutLines = List.unmodifiable(leftOutLines);

  final String foundText;

  /// One for each kind of thing the upload leaves out.
  final List<FolderLine> leftOutLines;

  /// Says that it is not the folder the waiting upload needs, so that it would
  /// be a new upload; null when it was picked for none.
  final String? anotherFolderText;

  @override
  List<Object?> get fields => [foundText, leftOutLines, anotherFolderText];
}
