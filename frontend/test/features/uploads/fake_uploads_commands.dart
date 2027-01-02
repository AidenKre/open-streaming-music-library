import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/upload_filter.dart';

/// Records every command the Uploads page sends, for widget tests that override
/// the providers of its commands. A command that it does not record fails.
class FakeUploadsCommands
    implements
        UploadsCommands,
        UploadAddingCommands,
        UploadRunsCommands,
        UploadsNoticeCommands {
  final calls = <String>[];

  /// The pages on the screen.
  final visible = <Object>{};

  @override
  void setPageVisible(Object page, {required bool isVisible}) =>
      isVisible ? visible.add(page) : visible.remove(page);

  @override
  void chooseFilter(UploadFilter filter) => calls.add('show ${filter.name}');

  @override
  void pressTryAgain() => calls.add('try again');

  @override
  void pressRowAction(String id, UploadRowAction action) =>
      calls.add('${action.name} $id');

  @override
  void pressAddFiles() => calls.add('add files');

  @override
  void pressAddFolder() => calls.add('add folder');

  @override
  void setImportWithoutReview({required bool isOn}) =>
      calls.add('import without review: $isOn');

  @override
  void pressChooseFolder(String runId) => calls.add('choose folder $runId');

  @override
  void pressStopReading() => calls.add('stop reading');

  @override
  void confirmFolder() => calls.add('upload the folder');

  @override
  void cancelFolder() => calls.add('cancel the folder');

  @override
  void pressReviewRun(String runId) => calls.add('review run $runId');

  @override
  void pressReviewBatch(String batchUuid) =>
      calls.add('review batch $batchUuid');

  @override
  void pressRetryRunImports(String runId) => calls.add('retry run $runId');

  @override
  void pressRetryBatchImports(String batchUuid) =>
      calls.add('retry batch $batchUuid');

  @override
  void pressCancelRun(String runId) => calls.add('cancel run $runId');

  @override
  void pressDismissRun(String runId) => calls.add('dismiss run $runId');

  @override
  void confirmCancelRun() => calls.add('confirm the cancel');

  @override
  void closeCancelQuestion() => calls.add('close the question');

  @override
  void dismissNotice() => calls.add('dismiss the notice');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
