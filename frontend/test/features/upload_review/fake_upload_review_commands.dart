import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/models/upload_duplicate_answer.dart';

/// Records every command the page sends, for widget tests that override the
/// two commands providers of the review.
class FakeUploadReviewCommands
    implements UploadReviewCommands, DuplicateChoicesCommands {
  final calls = <String>[];

  String _of(ShownFile shown) => '${shown.itemUuid} v${shown.reviewVersion}';

  @override
  void pressNext() => calls.add('next');

  @override
  void pressPrevious() => calls.add('previous');

  @override
  void changeTag(String key, Object? value) => calls.add('$key: $value');

  @override
  void setWritesTags({required bool writesTags}) =>
      calls.add('writes tags: $writesTags');

  @override
  void pressConfirm(ShownFile shown) => calls.add('confirm ${_of(shown)}');

  @override
  void pressSkip(ShownFile shown) => calls.add('skip ${_of(shown)}');

  @override
  void pressCancelFile(ShownFile shown) => calls.add('cancel ${_of(shown)}');

  @override
  void pressTryAgainFile(ShownFile shown) =>
      calls.add('try file ${_of(shown)}');

  @override
  void pressTryAgain() => calls.add('try again');

  @override
  Future<void> pressRefresh() async => calls.add('refresh');

  @override
  void pressShowNewFiles() => calls.add('show new files');

  @override
  void pressSettings() => calls.add('settings');

  @override
  void pressPreview() => calls.add('preview');

  @override
  void pressViewTrack(String trackUuid) => calls.add('view $trackUuid');

  @override
  void dismissNotice() => calls.add('dismiss');

  @override
  void pressAnswer(ShownFile shown, DuplicateAnswer answer) =>
      calls.add('${answer.name} ${_of(shown)}');

  @override
  void pressPlayTrack(String trackUuid) => calls.add('play $trackUuid');
}
