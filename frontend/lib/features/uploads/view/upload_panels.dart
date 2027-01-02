import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/view/upload_run_panel.dart';
import 'package:frontend/features/uploads/view/upload_storage_card.dart';
import 'package:frontend/features/uploads/view/uploads_measures.dart';

/// The folder that is being read, and each upload as a whole: how far it is,
/// and what can be done with it.
class UploadPanels extends ConsumerWidget {
  const UploadPanels({
    super.key,
    required this.measures,
    required this.canUseServer,
  });

  final UploadsMeasures measures;

  /// Whether what needs the server can be pressed.
  final bool canUseServer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final readText = ref.watch(
      uploadAddingStateProvider.select((adding) => adding.folderReadText),
    );
    final uploads = ref.watch(uploadRunsStateProvider);
    final isWide = measures.isWide;
    return Column(
      crossAxisAlignment: .stretch,
      spacing: isWide ? 8 : UploadsMeasures.betweenCards,
      children: [
        if (readText != null) FolderReadPanel(readText, isWide: isWide),
        for (final run in uploads.runs)
          UploadRunPanel(
            run,
            key: ValueKey(run.id),
            isWide: isWide,
            canUseServer: canUseServer,
          ),
        for (final upload in uploads.otherDeviceUploads)
          OtherDevicePanel(
            upload,
            key: ValueKey(upload.id),
            isWide: isWide,
            canUseServer: canUseServer,
          ),
      ],
    );
  }
}

/// What stands below the rows of a compact page: what is over the storage
/// limit, and the card of the limit.
class UploadLimits extends ConsumerWidget {
  const UploadLimits(
    this.storage, {
    super.key,
    required this.measures,
    required this.canUseServer,
  });

  /// Null where nothing is known of the room.
  final UploadStorageState? storage;
  final UploadsMeasures measures;
  final bool canUseServer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runs = ref.watch(
      uploadRunsStateProvider.select((uploads) => uploads.runs),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: UploadsMeasures.panelSides,
      ),
      child: Column(
        crossAxisAlignment: .stretch,
        spacing: UploadsMeasures.betweenCards,
        children: [
          for (final run in runs)
            if (run.limitText != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: UploadsMeasures.unframedSides,
                ),
                child: UploadLimitPart(run, canUseServer: canUseServer),
              ),
          if (storage case final storage?)
            UploadStorageCard(storage, isWide: false),
        ],
      ),
    );
  }
}
