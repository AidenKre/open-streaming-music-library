import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/field_suggester.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now beside the files of a review.
typedef UploadReviewReading = ({
  /// Null: not known yet.
  UploadsOverview? overview,

  /// The tags that can be edited.
  List<FieldDescriptor> tags,
  ServerBlockedReason blocked,
  bool isOffline,
  SyncLine syncLine,
  TagSuggestions? suggestions,

  /// Without its position, which changes all the time.
  PreviewState preview,
});

/// The view model of the page listens to this only, so that no change reaches
/// it while the page is not drawn (see `keepWhileOpen`). The preview ends then
/// too, as nothing else of the page listens to it.
final uploadReviewReadingProvider = Provider.autoDispose
    .family<UploadReviewReading, OpenUploadReview>((ref, opened) {
      final info = ref.watch(appInfoProvider).value;
      final tags = info == null ? null : editableFieldsFor(info, 'track');
      return (
        overview: ref.watch(uploadsOverviewProvider),
        tags: tags == null || tags.isEmpty ? defaultEditableTrackFields : tags,
        blocked: ref.watch(serverBlockedProvider),
        isOffline: ref.watch(offlineModeProvider),
        syncLine: ref.watch(syncLineProvider),
        suggestions: ref.watch(fieldSuggesterProvider(opened)),
        preview: ref.watch(
          previewStateProvider.select(
            (preview) =>
                PreviewState(source: preview.source, status: preview.status),
          ),
        ),
      );
    });

/// Plays [source], or pauses it or goes on with it when it is what [preview]
/// has.
void togglePreview(
  PreviewCommands commands,
  PreviewState preview,
  PreviewSource source,
) {
  if (preview.source != source) {
    switch (source) {
      case StagedUploadPreview(:final itemUuid):
        commands.playStaged(itemUuid);
      case LibraryTrackPreview(:final trackUuid):
        commands.playLibraryTrack(trackUuid);
    }
  } else if (previewIsActive(preview.status)) {
    commands.pause();
  } else {
    commands.resume();
  }
}
