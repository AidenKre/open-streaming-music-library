import 'package:frontend/features/downloads/viewmodel/download_quality_prompt.dart';

/// Asks for a quality of downloads, one question at a time.
abstract interface class DownloadQualityCommands {
  /// Opens the question over whatever is on screen, and tells how it ended. The
  /// view model has shown the toast by then, if there is something to say, so
  /// the caller shows none. A question that is still open is cancelled.
  Future<QualityAnswer> askQuality(QualityPurpose purpose);

  /// Answers the open question with a quality that it offers: stores it as the
  /// default, or starts the one download in it.
  void chooseQuality(String quality);

  /// Closes the open question and changes nothing.
  void cancelQuality();
}

/// What the user can do on the Downloads page. A command that the state does
/// not offer does nothing. What did not go through is told in a toast, also
/// when the page has gone by then.
abstract interface class DownloadsCommands implements DownloadQualityCommands {
  /// Opens the library to pick what to download.
  void pressDownloadMusic();

  /// Cancels the download of the track [id], whether it waits or runs.
  void pressCancel(String id);

  /// Cancels the tracks of the album [albumId] that wait. Those that already
  /// download go on.
  void pressCancelAlbum(int albumId);

  /// Queues the failed download of the track [id] again, in the quality that
  /// was asked for. A track that the library no longer has keeps its row, and
  /// the toast says so.
  void pressTryAgain(String id);

  /// Empties the list of the finished downloads. The files stay.
  void pressClear();

  /// Downloads the changed track [id] again, in the quality it has. The old
  /// file stays until the new one is there. The toast says that it is queued,
  /// or that it could not be.
  void pressRedownloadChanged(String id);

  /// Does what [pressRedownloadChanged] does for each changed track that does
  /// not wait or download already. The toast says how many could not be queued.
  void pressRedownloadAllChanged();

  /// Takes the track [id] off the changed ones until it changes again.
  void pressDismissChanged(String id);

  /// Dismisses the changed tracks that the state has now; one that comes later
  /// stays.
  void pressDismissAllChanged();

  /// Downloads the damaged track [id] again, in the quality it has. Its toast
  /// comes only when it could not be queued.
  void pressRedownloadDamaged(String id);

  /// Does what [pressRedownloadDamaged] does for each damaged track that does
  /// not wait or download already. The toast says how many could not be queued.
  void pressRedownloadAllDamaged();

  /// Deletes the damaged file of the track [id] from this device, and cancels
  /// a new download of it.
  void pressDeleteDamaged(String id);
}
