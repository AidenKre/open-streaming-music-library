import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/upload_review/viewmodel/duplicate_choices_state.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_commands.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_reading.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_state.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_view_model.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/upload_duplicate_answer.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:riverpod/riverpod.dart';

/// The answers about the possible duplicates of the file on screen, which the
/// view model of the review carries out.
class DuplicateChoicesViewModel extends ViewModel<DuplicateChoices>
    implements DuplicateChoicesCommands {
  DuplicateChoicesViewModel(this.opened);

  /// The page as it was opened.
  final OpenUploadReview opened;

  ReviewedFile? _file;
  late PreviewState _preview;

  @override
  DuplicateChoices build() {
    final file = _file = ref.watch(
      uploadReviewStateProvider(opened).select((review) => review.file),
    );
    _preview = ref.watch(
      uploadReviewReadingProvider(opened).select((reading) => reading.preview),
    );
    final banners = file?.duplicates.banners ?? const <DuplicateBanner>[];
    return DuplicateChoices(
      answers: {
        for (final banner in banners) banner.kind: _answersFor(banner, file!),
      },
      chosenTexts: {
        for (final banner in banners)
          if (_groupOf(banner) case final group? when !banner.needsChoice)
            banner.kind: duplicateChosenText(group),
      },
      conflictAnswers: [
        if (file?.conflict != null) ...[
          _useExisting(file!),
          DuplicateAnswerButton(
            DuplicateAnswer.backToReview,
            isOn: file.canGoBackToReview,
          ),
        ],
      ],
      canPlayTracks: file?.canPlayTracks ?? false,
      playingTrackUuid: switch (_preview) {
        PreviewState(
          source: LibraryTrackPreview(:final trackUuid),
          :final status,
        )
            when previewIsActive(status) =>
          trackUuid,
        _ => null,
      },
    );
  }

  /// Null for a match by sound, which needs no answer.
  DuplicateGroup? _groupOf(DuplicateBanner banner) => switch (banner.kind) {
    DuplicateBannerKind.exactLibrary => DuplicateGroup.library,
    DuplicateBannerKind.exactStaged => DuplicateGroup.staged,
    DuplicateBannerKind.fingerprintLibrary ||
    DuplicateBannerKind.fingerprintStaged => null,
  };

  List<DuplicateAnswerButton> _answersFor(
    DuplicateBanner banner,
    ReviewedFile file,
  ) => switch (banner.kind) {
    DuplicateBannerKind.exactLibrary => [
      _useExisting(file),
      if (banner.needsChoice)
        DuplicateAnswerButton(
          DuplicateAnswer.importAsSeparateTrack,
          isOn: file.canDecideDuplicates,
        ),
    ],
    DuplicateBannerKind.exactStaged => [
      if (banner.needsChoice)
        DuplicateAnswerButton(
          DuplicateAnswer.importBoth,
          isOn: file.canDecideDuplicates,
        ),
      DuplicateAnswerButton(DuplicateAnswer.cancelFile, isOn: file.canCancel),
    ],
    DuplicateBannerKind.fingerprintLibrary => [
      DuplicateAnswerButton(
        DuplicateAnswer.dontImport,
        isOn: file.dontImportTrackUuid != null,
      ),
    ],
    DuplicateBannerKind.fingerprintStaged => const [],
  };

  DuplicateAnswerButton _useExisting(ReviewedFile file) =>
      DuplicateAnswerButton(
        DuplicateAnswer.useExistingTrack,
        isOn: file.useExistingTrackUuid != null,
      );

  @override
  void pressAnswer(ShownFile shown, DuplicateAnswer answer) {
    final isOffered = [
      ...state.answers.values.expand((buttons) => buttons),
      ...state.conflictAnswers,
    ].contains(DuplicateAnswerButton(answer, isOn: true));
    if (!isOffered) return;
    final review = ref.read(uploadReviewStateProvider(opened).notifier);
    switch (answer) {
      case DuplicateAnswer.useExistingTrack:
        review.useTrack(shown, _file!.useExistingTrackUuid);
      case DuplicateAnswer.dontImport:
        review.useTrack(shown, _file!.dontImportTrackUuid);
      case DuplicateAnswer.importAsSeparateTrack:
        review.importBeside(shown, DuplicateGroup.library);
      case DuplicateAnswer.importBoth:
        review.importBeside(shown, DuplicateGroup.staged);
      case DuplicateAnswer.cancelFile:
        review.pressCancelFile(shown);
      case DuplicateAnswer.backToReview:
        review.sendBackToReview(shown);
    }
  }

  @override
  void pressPlayTrack(String trackUuid) {
    final isPlaying = state.playingTrackUuid == trackUuid;
    if (!isPlaying && !(state.canPlayTracks && _hasTrack(trackUuid))) return;
    togglePreview(
      ref.read(previewCommandsProvider),
      _preview,
      LibraryTrackPreview(trackUuid),
    );
  }

  bool _hasTrack(String trackUuid) => [
    for (final banner in _file?.duplicates.banners ?? const <DuplicateBanner>[])
      ...banner.rows,
    ...?_file?.conflict?.rows,
  ].any((row) => row.trackUuid == trackUuid);
}

final duplicateChoicesProvider = NotifierProvider.autoDispose
    .family<DuplicateChoicesViewModel, DuplicateChoices, OpenUploadReview>(
      DuplicateChoicesViewModel.new,
    );

final duplicateChoicesCommandsProvider = Provider.autoDispose
    .family<DuplicateChoicesCommands, OpenUploadReview>(
      (ref, opened) => ref.watch(duplicateChoicesProvider(opened).notifier),
    );
