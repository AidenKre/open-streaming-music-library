import 'package:frontend/features/downloads/downloads_viewmodel.dart';

/// Records every command the question for a quality sends, for widget tests
/// that override `downloadQualityCommandsProvider`.
class FakeDownloadQualityCommands implements DownloadQualityCommands {
  final calls = <String>[];

  @override
  Future<QualityAnswer> askQuality(QualityPurpose purpose) async {
    calls.add('ask quality');
    return QualityAnswer.cancelled;
  }

  @override
  void chooseQuality(String quality) => calls.add('choose $quality');

  @override
  void cancelQuality() => calls.add('cancel quality');
}

/// Records every command a view of the downloads sends, for widget tests that
/// override `downloadsCommandsProvider`.
class FakeDownloadsCommands implements DownloadsCommands {
  final calls = <String>[];

  @override
  void pressDownloadMusic() => calls.add('download music');

  @override
  void pressCancel(String id) => calls.add('cancel $id');

  @override
  void pressCancelAlbum(int albumId) => calls.add('cancel album $albumId');

  @override
  void pressTryAgain(String id) => calls.add('try again $id');

  @override
  void pressClear() => calls.add('clear');

  @override
  void pressRedownloadChanged(String id) => calls.add('redownload changed $id');

  @override
  void pressRedownloadAllChanged() => calls.add('redownload all changed');

  @override
  void pressDismissChanged(String id) => calls.add('dismiss changed $id');

  @override
  void pressDismissAllChanged() => calls.add('dismiss all changed');

  @override
  void pressRedownloadDamaged(String id) => calls.add('redownload damaged $id');

  @override
  void pressRedownloadAllDamaged() => calls.add('redownload all damaged');

  @override
  void pressDeleteDamaged(String id) => calls.add('delete damaged $id');
}
