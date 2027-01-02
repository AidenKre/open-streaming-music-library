import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';

/// Records what the sheet of a deletion review reports.
class FakeDeletionReviewCommands implements DeletionReviewCommands {
  final calls = <String>[];

  @override
  void pressRefresh(String id) => calls.add('refresh $id');

  @override
  void pressRemove(String id) => calls.add('remove $id');

  @override
  void pressReviewAgain() => calls.add('review again');

  @override
  void typeNumber(String text) => calls.add('type $text');

  @override
  void pressDelete() => calls.add('delete');

  @override
  void pressCancel() => calls.add('cancel');
}
