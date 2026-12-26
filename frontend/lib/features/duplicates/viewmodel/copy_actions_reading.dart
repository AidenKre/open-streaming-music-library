import 'package:frontend/features/duplicates/viewmodel/duplicates_view_model.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/deletion/server_delete_availability.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/live_value.dart';
import 'package:riverpod/riverpod.dart';

typedef CopyActionsReading = ({
  /// `DuplicatePair.id`; null without a pair.
  String? pairId,

  /// Both copies of the pair in the library on this device, by their uuid; null
  /// for one that is not there.
  Map<String, TrackUI?> tracks,
  bool canStream,
  bool offersDelete,
  bool areDeletionsKnown,
  Map<String, DeleteJob> jobs,
});

/// What the app knows now of the two copies on screen, but for the preview.
final copyActionsReadingProvider = Provider.autoDispose<CopyActionsReading>((
  ref,
) {
  final (pair, areDeletionsKnown) = ref.watch(
    duplicatesStateProvider.select(
      (page) => (page.pair, page.areDeletionsKnown),
    ),
  );
  return (
    pairId: pair?.id,
    tracks: {
      for (final copy in [?pair?.a, ?pair?.b])
        copy.id: ref.watch(libraryTrackProvider(copy.id)).value,
    },
    canStream: !ref.watch(streamsUnavailableNowProvider),
    offersDelete:
        serverDeleteAvailabilityOf(
          ref.watch(libraryToolsFeatureProvider),
          offline: ref.watch(offlineModeProvider),
        ) ==
        ServerDeleteAvailability.enabled,
    areDeletionsKnown: areDeletionsKnown,
    jobs: liveValue(ref, ref.watch(deleteJobsManagerProvider).jobs),
  );
});
