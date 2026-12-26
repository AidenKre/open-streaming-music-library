import 'dart:typed_data';
import 'package:frontend/features/upload_review/viewmodel/upload_review_commands.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/models/upload_duplicate_summary.dart';

/// The review of an upload, one file at a time.
class UploadReviewState extends ValueEqual {
  UploadReviewState({
    required this.status,
    required this.positionText,
    required this.file,
    required this.picture,
    required List<FieldDescriptor> tags,
    required Map<String, Object?> stored,
    required this.edit,
    required this.suggestions,
    required this.tagWriting,
    required this.preview,
    required this.isSending,
    required this.canGoBack,
    required this.canGoOn,
    required this.hasNewFiles,
    required this.outcome,
    required this.duplicateSummary,
    required this.notice,
    required this.syncLine,
    required this.canRefresh,
  }) : tags = List.unmodifiable(tags),
       stored = Map.unmodifiable(stored);

  final LoadStatus status;

  /// Such as "File 1 of 3"; null without a file.
  final String? positionText;

  /// The file on screen; null until the files are read, and without any.
  final ReviewedFile? file;

  /// The picture inside [file]; null while it loads, and when there is none or
  /// it could not be read.
  final UploadPicture? picture;

  /// The tags of the form, in its order.
  final List<FieldDescriptor> tags;

  /// The tags [file] has, by the key of the field.
  final Map<String, Object?> stored;

  /// What the user changed in [stored].
  final MetadataEdit edit;
  final TagSuggestions? suggestions;
  final TagWriting tagWriting;
  final ReviewPreview preview;

  /// Whether an action on [file] is being sent; every button for one is off.
  final bool isSending;
  final bool canGoBack;
  final bool canGoOn;

  /// Whether files became ready that the review does not have yet.
  final bool hasNewFiles;

  /// What came of the last file; null before the first.
  final ReviewOutcome? outcome;

  /// What the server found about all files; null until they are read.
  final DuplicateSummary? duplicateSummary;

  /// What the last action came to, until it is dismissed or another is taken.
  final String? notice;

  final SyncLine syncLine;
  final bool canRefresh;

  /// Whether what [file] may be a copy of is still asked about. It stays while
  /// the file is sent, so that the page does not jump.
  bool get asksAboutDuplicates {
    final file = this.file;
    return file != null && (file.isEditable || file.isImporting || isSending);
  }

  /// Whether [source] is [file], or a possible duplicate of it.
  bool previews(PreviewSource source) => switch (source) {
    StagedUploadPreview(:final itemUuid) => itemUuid == file?.shown.itemUuid,
    LibraryTrackPreview(:final trackUuid) => file?.names(trackUuid) ?? false,
  };

  @override
  List<Object?> get fields => [
    status,
    positionText,
    file,
    picture,
    tags,
    stored,
    edit,
    suggestions,
    tagWriting,
    preview,
    isSending,
    canGoBack,
    canGoOn,
    hasNewFiles,
    outcome,
    duplicateSummary,
    notice,
    syncLine,
    canRefresh,
  ];
}

/// One file of the review, and what can be done with it now: nothing while an
/// action on it is being sent.
class ReviewedFile extends ValueEqual {
  const ReviewedFile({
    required this.shown,
    required this.name,
    required this.statusText,
    required this.errorText,
    required this.isEditable,
    required this.isImporting,
    required this.isDone,
    required this.canConfirm,
    required this.canSkip,
    required this.canCancel,
    required this.offersTryAgain,
    required this.trackUuid,
    required this.duplicates,
    required this.conflict,
    required this.canDecideDuplicates,
    required this.useExistingTrackUuid,
    required this.dontImportTrackUuid,
    required this.canGoBackToReview,
    required this.canPlayTracks,
  });

  final ShownFile shown;
  final String name;
  final String statusText;
  final String? errorText;

  /// Whether the file waits for its review.
  final bool isEditable;
  final bool isImporting;

  /// Whether it was imported or closed as a duplicate.
  final bool isDone;
  final bool canConfirm;
  final bool canSkip;
  final bool canCancel;
  final bool offersTryAgain;

  /// The library's track of a file that is done; null until the library has it.
  final String? trackUuid;

  final DuplicateBanners duplicates;

  /// What the server found once the import was confirmed; null when nothing.
  final DuplicateConflictView? conflict;

  final bool canDecideDuplicates;

  /// The track that can stand for the file; null when there is none.
  final String? useExistingTrackUuid;

  /// As [useExistingTrackUuid], for a track that only sounds the same.
  final String? dontImportTrackUuid;
  final bool canGoBackToReview;

  /// Whether the library's tracks in [duplicates] and [conflict] can play.
  final bool canPlayTracks;

  /// Whether [duplicates] or [conflict] has the library's track [trackUuid].
  bool names(String trackUuid) => [
    for (final banner in duplicates.banners) ...banner.rows,
    ...?conflict?.rows,
  ].any((row) => row.trackUuid == trackUuid);

  @override
  List<Object?> get fields => [
    shown,
    name,
    statusText,
    errorText,
    isEditable,
    isImporting,
    isDone,
    canConfirm,
    canSkip,
    canCancel,
    offersTryAgain,
    trackUuid,
    duplicates,
    conflict,
    canDecideDuplicates,
    useExistingTrackUuid,
    dontImportTrackUuid,
    canGoBackToReview,
    canPlayTracks,
  ];
}

/// The picture inside an uploaded file.
class UploadPicture extends ValueEqual {
  const UploadPicture(this.itemUuid, this.bytes);

  final String itemUuid;
  final Uint8List bytes;

  /// The picture inside a file never changes.
  @override
  List<Object?> get fields => [itemUuid, bytes.length];
}

/// The switch "Write these tags into the imported file".
class TagWriting extends ValueEqual {
  const TagWriting({
    required this.isOn,
    required this.canChange,
    required this.text,
  });

  final bool isOn;

  /// False for a type of file that cannot take tags.
  final bool canChange;

  /// The line below the switch.
  final String text;

  @override
  List<Object?> get fields => [isOn, canChange, text];
}

/// The button that plays the file on screen.
class ReviewPreview extends ValueEqual {
  const ReviewPreview({
    required this.isPlaying,
    required this.isOn,
    required this.message,
  });

  /// Whether the file plays or is about to: the button pauses it.
  final bool isPlaying;
  final bool isOn;

  /// Why the preview does not play; null when there is nothing to say.
  final String? message;

  @override
  List<Object?> get fields => [isPlaying, isOn, message];
}

/// What came of a file.
class ReviewOutcome extends ValueEqual {
  const ReviewOutcome({required this.text, required this.trackUuid});

  final String text;

  /// The track to view; null until the library has it.
  final String? trackUuid;

  @override
  List<Object?> get fields => [text, trackUuid];
}
