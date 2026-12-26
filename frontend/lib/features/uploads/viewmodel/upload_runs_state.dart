import 'package:frontend/models/app/value_equal.dart';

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
    required this.statusText,
    required this.tallyText,
    required this.failedImports,
    required this.isRetryingImports,
    required this.offersReview,
    required this.offersChooseFolder,
    required this.offersCancel,
    required this.offersDismiss,
  });

  final String id;
  final String name;

  /// Null: nothing to say beside [tallyText].
  final String? statusText;

  /// "5,000 files · 4,812 imported · …"; null while unknown.
  final String? tallyText;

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
    statusText,
    tallyText,
    failedImports,
    isRetryingImports,
    offersReview,
    offersChooseFolder,
    offersCancel,
    offersDismiss,
  ];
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
