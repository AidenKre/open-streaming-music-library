import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/upload_review/upload_review.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_reading.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/models/upload_duplicate_summary.dart';
import 'package:frontend/services/session_service.dart';

import '../../../helpers/duplicate_check_fixtures.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../ui/common/approved_tag_forms.dart' show lateRain;
import '../fake_upload_review_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;
export '../fake_upload_review_commands.dart';

final opened = OpenUploadReview(batchUuid: 'b-1');

UploadReviewPage reviewPageUnderTest() => UploadReviewPage(opened: opened);

/// The library's match of the approved page.
Map<String, dynamic> approvedMatch([String uuid = 't-1']) {
  final match = libraryMatchJson(
    uuid,
    title: 'Late Rain',
    album: 'Signal Drift',
    codec: null,
    bitrateKbps: null,
    durationS: 135,
  );
  (match['track'] as Map<String, dynamic>)['artist'] = null;
  return match;
}

DuplicateBanners bannersOf(List<Map<String, dynamic>> matches) =>
    DuplicateBanners.of(
      reviewItem('u1', check: duplicateCheckJson(matches: matches)),
    );

DuplicateConflictView conflictOf(List<Map<String, dynamic>> matches) =>
    DuplicateConflictView.of(
      reviewItem('u1', state: 'duplicate_conflict', conflicts: matches),
    );

/// The file of the approved page, with what can be done with it.
ReviewedFile reviewedFile({
  String uuid = 'u1',
  int version = 3,
  String statusText = 'Ready for review',
  String? errorText,
  bool isEditable = true,
  bool isImporting = false,
  bool isDone = false,
  bool? canAct,
  bool? canConfirm,
  bool? canCancel,
  bool offersTryAgain = false,
  String? trackUuid,
  DuplicateBanners? duplicates,
  DuplicateConflictView? conflict,
  bool canPlayTracks = true,
}) {
  final banners = duplicates ?? bannersOf([approvedMatch()]);
  final acts = canAct ?? (isEditable && !isImporting && !isDone);
  return ReviewedFile(
    shown: (itemUuid: uuid, reviewVersion: version),
    name: 'Late Rain.mp3',
    statusText: statusText,
    errorText: errorText,
    isEditable: isEditable,
    isImporting: isImporting,
    isDone: isDone,
    canConfirm: canConfirm ?? acts,
    canSkip: acts,
    canCancel: canCancel ?? acts,
    offersTryAgain: offersTryAgain,
    trackUuid: trackUuid,
    duplicates: banners,
    conflict: conflict,
    canDecideDuplicates: acts,
    useExistingTrackUuid: acts || conflict != null
        ? banners.useExistingTrackUuid ?? conflict?.useExistingTrackUuid
        : null,
    dontImportTrackUuid: acts ? banners.dontImportTrackUuid : null,
    canGoBackToReview: conflict != null,
    canPlayTracks: canPlayTracks,
  );
}

const writesNotTags = TagWriting(
  isOn: false,
  canChange: true,
  text: 'Your original file is never changed.',
);

/// The review as the approved page has it, but for the switch, which is off.
UploadReviewState reviewState({
  LoadStatus status = const ReadyStatus(),
  String? positionText = 'File 1 of 1',
  ReviewedFile? file,
  bool hasFile = true,
  UploadPicture? picture,
  Map<String, Object?> stored = lateRain,
  MetadataEdit edit = const MetadataEdit.empty(),
  TagWriting tagWriting = writesNotTags,
  ReviewPreview preview = const ReviewPreview(
    isPlaying: false,
    isOn: true,
    message: null,
  ),
  bool isSending = false,
  bool canGoBack = false,
  bool canGoOn = false,
  bool hasNewFiles = false,
  ReviewOutcome? outcome,
  DuplicateSummary? duplicateSummary,
  String? notice,
  SyncLine syncLine = const NoSyncLine(),
  bool canRefresh = true,
}) => UploadReviewState(
  status: status,
  positionText: hasFile ? positionText : null,
  file: hasFile ? file ?? reviewedFile() : null,
  picture: picture,
  tags: defaultEditableTrackFields,
  stored: stored,
  edit: edit,
  suggestions: null,
  tagWriting: tagWriting,
  preview: preview,
  isSending: isSending,
  canGoBack: canGoBack,
  canGoOn: canGoOn,
  hasNewFiles: hasNewFiles,
  outcome: outcome,
  duplicateSummary: duplicateSummary,
  notice: notice,
  syncLine: syncLine,
  canRefresh: canRefresh,
);

final loadingReview = reviewState(
  status: const LoadingStatus(),
  hasFile: false,
  canRefresh: true,
);

final emptyReview = reviewState(
  status: const EmptyStatus(message: 'Nothing to review right now.'),
  hasFile: false,
);

final failedReview = reviewState(
  status: const ErrorStatus(
    message: "Couldn't load the files to review.",
    canRetry: true,
  ),
  hasFile: false,
);

/// Gives the page [state], with the real answers about its duplicates, and has
/// the commands recorded in [commands].
List<Override> reviewFakes(
  UploadReviewState state, {
  FakeUploadReviewCommands? commands,
  PreviewState playing = const PreviewState(),
}) {
  final recorded = commands ?? FakeUploadReviewCommands();
  return [
    uploadReviewStateProvider(opened).overrideWithBuild((_, _) => state),
    uploadReviewReadingProvider(opened).overrideWithValue((
      overview: null,
      tags: defaultEditableTrackFields,
      blocked: ServerBlockedReason.none,
      isOffline: false,
      syncLine: state.syncLine,
      suggestions: null,
      preview: playing,
    )),
    uploadReviewCommandsProvider(opened).overrideWithValue(recorded),
    duplicateChoicesCommandsProvider(opened).overrideWithValue(recorded),
  ];
}

/// Shows the page alone in [state], in a window as high as all of it needs, and
/// returns what records its commands.
Future<FakeUploadReviewCommands> showReview(
  WidgetTester tester,
  UploadReviewState state, {
  double width = 390,
  PreviewState playing = const PreviewState(),
}) async {
  final commands = FakeUploadReviewCommands();
  await pumpApp(
    tester,
    reviewPageUnderTest(),
    surface: Size(width, 2400),
    overrides: reviewFakes(state, commands: commands, playing: playing),
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: osmlApp(.dark, page),
    ),
  );
  await tester.pump();
  return commands;
}

/// Gives the page on the screen another [state].
Future<void> changeReview(WidgetTester tester, UploadReviewState state) async {
  ProviderScope.containerOf(
    tester.element(find.byType(UploadReviewPage)),
  ).read(uploadReviewStateProvider(opened).notifier).state = state;
  await tester.pump();
}
