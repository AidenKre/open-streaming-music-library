import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/count_text.dart';

/// The uploads as wholes: what was added at once.
class UploadRunsState extends ValueEqual {
  UploadRunsState({
    required List<UploadRunEntry> runs,
    required List<UploadBatchEntry> otherDeviceUploads,
    required this.cancelQuestion,
  }) : runs = List.unmodifiable(runs),
       otherDeviceUploads = List.unmodifiable(otherDeviceUploads);

  /// Those added on this device, newest first.
  final List<UploadRunEntry> runs;

  /// Those added elsewhere, newest first.
  final List<UploadBatchEntry> otherDeviceUploads;
  final CancelRunQuestion? cancelQuestion;

  @override
  List<Object?> get fields => [runs, otherDeviceUploads, cancelQuestion];
}

class UploadRunEntry extends ValueEqual {
  const UploadRunEntry({
    required this.id,
    required this.name,
    required this.isFolder,
    required this.statusText,
    required this.tallyText,
    required this.progress,
    required this.ignoredText,
    required this.limitText,
    required this.failedImports,
    required this.isRetryingImports,
    required this.offersReview,
    required this.offersChooseFolder,
    required this.offersCancel,
    required this.offersDismiss,
  });

  final String id;
  final String name;
  final bool isFolder;

  /// Null: nothing to say beside [tallyText].
  final String? statusText;

  /// "5,000 files · 4,812 imported · …"; null while unknown.
  final String? tallyText;

  /// Null while unknown, and for an upload that was cancelled.
  final UploadRunProgress? progress;

  /// How many files of its folder are no audio files. Null when there are none
  /// and while unknown.
  final String? ignoredText;

  /// What can be done about the files that are over the storage limit, which
  /// [statusText] counts; null when there are none.
  final String? limitText;

  /// Null while unknown.
  final int? failedImports;
  final bool isRetryingImports;
  final bool offersReview;
  final bool offersChooseFolder;
  final bool offersCancel;
  final bool offersDismiss;

  @override
  List<Object?> get fields => [
    id,
    name,
    isFolder,
    statusText,
    tallyText,
    progress,
    ignoredText,
    limitText,
    failedImports,
    isRetryingImports,
    offersReview,
    offersChooseFolder,
    offersCancel,
    offersDismiss,
  ];
}

/// How many files of an upload are done: sent, or ended in another way.
class UploadRunProgress extends ValueEqual {
  const UploadRunProgress({required this.done, required this.total});

  final int done;

  /// At least 1.
  final int total;

  /// "4 of 7 done".
  String get text => '${formatCount(done)} of ${formatCount(total)} done';

  /// From 0 to 1.
  double get fraction => done / total;

  @override
  List<Object?> get fields => [done, total];
}

class UploadBatchEntry extends ValueEqual {
  const UploadBatchEntry({
    required this.id,
    required this.name,
    required this.tallyText,
    required this.failedImports,
    required this.isRetryingImports,
    required this.offersReview,
  });

  final String id;
  final String name;

  /// Null while unknown.
  final String? tallyText;

  /// Null while unknown.
  final int? failedImports;
  final bool isRetryingImports;
  final bool offersReview;

  @override
  List<Object?> get fields => [
    id,
    name,
    tallyText,
    failedImports,
    isRetryingImports,
    offersReview,
  ];
}

/// Whether to cancel an upload. It follows the upload while it is open, and is
/// gone with it.
class CancelRunQuestion extends ValueEqual {
  const CancelRunQuestion({
    required this.title,
    required this.text,
    required this.confirmLabel,
    required this.closeLabel,
  });

  final String title;

  /// How many files end and how many are kept, without a number that is
  /// unknown; or that nothing is left to cancel.
  final String text;

  /// Null when nothing is left to cancel.
  final String? confirmLabel;
  final String closeLabel;

  @override
  List<Object?> get fields => [title, text, confirmLabel, closeLabel];
}
