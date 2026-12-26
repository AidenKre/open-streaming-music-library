import 'package:frontend/models/upload_duplicate_answer.dart';

/// A file as it was drawn when a button was pressed: the review can have moved
/// on since, or the server can have changed the file.
typedef ShownFile = ({String itemUuid, int reviewVersion});

/// What the user does on the review page of an upload. A press on what the
/// state does not offer does nothing.
abstract interface class UploadReviewCommands {
  void pressNext();

  void pressPrevious();

  /// The user changed the tag [key]; a null [value] clears it.
  void changeTag(String key, Object? value);

  void setWritesTags({required bool writesTags});

  /// Imports [shown] with its edits. When that is not what is on screen any
  /// more, or cannot be imported now, the state's notice says so.
  void pressConfirm(ShownFile shown);

  /// Imports [shown] with the tags the file has; else as [pressConfirm].
  void pressSkip(ShownFile shown);

  void pressCancelFile(ShownFile shown);

  /// Try again for [shown]: imports it as it is, or sends it again.
  void pressTryAgainFile(ShownFile shown);

  /// Try again after the files could not be read.
  void pressTryAgain();

  /// Syncs the library, and then reads the files again. Completes once the sync
  /// has ended, however it did; pressed again until then it starts no second.
  Future<void> pressRefresh();

  /// Adds the files that became ready since the last read.
  void pressShowNewFiles();

  /// Opens the settings, where this device can be reset.
  void pressSettings();

  /// Plays the file on screen, or pauses it.
  void pressPreview();

  /// Opens the library's track [trackUuid], which the state offers to view.
  void pressViewTrack(String trackUuid);

  void dismissNotice();
}

/// What the user does about the possible duplicates of the file on screen.
abstract interface class DuplicateChoicesCommands {
  void pressAnswer(ShownFile shown, DuplicateAnswer answer);

  /// Plays a library track the file may be a copy of, or pauses it.
  void pressPlayTrack(String trackUuid);
}
