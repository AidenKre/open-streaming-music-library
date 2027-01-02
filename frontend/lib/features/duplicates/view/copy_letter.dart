import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/ui/design/tokens.dart';

/// Which of the two copies of a pair a panel or a button is of.
enum CopyLetter {
  a('A', OsmlColor.firstInk),
  b('B', OsmlColor.secondInk);

  const CopyLetter(this.letter, this.ink);

  final String letter;
  final OsmlColor ink;

  /// [copy] as a screen reader tells it from the other one, which often has
  /// the same title and format.
  String spoken(DuplicateCopy copy) =>
      'copy $letter, ${copy.title}, ${copy.format}';
}
