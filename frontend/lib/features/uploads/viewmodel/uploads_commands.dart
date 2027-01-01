import 'package:frontend/features/uploads/viewmodel/uploads_state.dart';
import 'package:frontend/models/upload_filter.dart';

/// What the user can do with the list of the Uploads page and its rows.
abstract interface class UploadsCommands {
  /// [page], one of the places that draw the Uploads page, is on screen or no
  /// longer. The state of the uploads is asked of the server while one is and
  /// the app is in front.
  void setPageVisible(Object page, {required bool isVisible});

  void chooseFilter(UploadFilter filter);

  /// Reads a list or rows that could not be read once more.
  void pressTryAgain();

  /// Does [action] on the upload [id] as it is now, not as it was drawn.
  /// Nothing happens when it no longer offers it, or while the same action on
  /// it is under way.
  void pressRowAction(String id, UploadRowAction action);
}

/// Adding files and folders. What goes wrong is told in the page's notice.
abstract interface class UploadAddingCommands {
  void pressAddFiles();

  /// Has the person pick a folder. That of an upload which waits for its folder
  /// continues it, any other is asked about first.
  void pressAddFolder();

  /// Has the person pick the folder of the upload [runId], which waits for it.
  /// Another folder is asked about as in [pressAddFolder].
  void pressChooseFolder(String runId);

  /// What was found so far is dropped.
  void pressStopReading();

  void setImportWithoutReview({required bool isOn});

  /// Uploads the folder the question is about.
  void confirmFolder();

  void cancelFolder();
}

/// What the user can do with an upload as a whole. A press on what it does not
/// offer now does nothing.
abstract interface class UploadRunsCommands {
  /// Reviews the files of the upload [runId] that need it, batch by batch.
  void pressReviewRun(String runId);

  void pressReviewBatch(String batchUuid);

  /// Imports the files of the upload [runId] again whose import failed.
  void pressRetryRunImports(String runId);

  void pressRetryBatchImports(String batchUuid);

  /// Asks whether to cancel the upload [runId], with the server's numbers.
  void pressCancelRun(String runId);

  void confirmCancelRun();

  void closeCancelQuestion();

  /// Takes the upload [runId], which ended with files over the storage limit,
  /// off the page and out of the notifications for good.
  void pressDismissRun(String runId);
}

/// What the user can do on the page of an archive's files.
abstract interface class UploadChildrenCommands {
  /// The end of the list is near. Does nothing when every file is listed, and
  /// after a page that could not be read, which only [pressTryAgain] reads
  /// again.
  void loadMore();

  /// Reads what could not be read once more.
  void pressTryAgain();

  /// Reviews the archive's file [itemUuid] when it is ready for that.
  void pressReview(String itemUuid);

  /// The page is in view again after something lay over all of it, such as
  /// the review: reads the listed files again.
  void onShownAgain();
}

abstract interface class UploadsNoticeCommands {
  void dismissNotice();
}
