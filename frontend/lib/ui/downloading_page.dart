import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/ui/downloads_controller.dart';

/// Persistent view of the download queue. Active jobs sit at the top with
/// progress indicators, queued jobs in the middle, and finished jobs at the
/// bottom. The list resets only on app restart or by tapping "Clear" — that's
/// the user's explicit requirement, so we don't auto-prune.
class DownloadingPage extends ConsumerWidget {
  const DownloadingPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final manager = ref.watch(downloadManagerListenableProvider);
    final jobs = manager.snapshot();

    // Stable order within each bucket: insertion order, since we don't
    // reorder underneath.
    final active = jobs.where((j) => j.isActive).toList();
    final queued = jobs.where((j) => j.isQueued).toList();
    final finished = jobs.where((j) => j.isCompleted || j.isFailed).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Downloads'),
        actions: [
          if (finished.isNotEmpty)
            TextButton(
              onPressed: ref.read(downloadsControlsProvider).clearFinished,
              child: const Text('Clear'),
            ),
        ],
      ),
      body: jobs.isEmpty
          ? const Center(child: Text('No downloads yet.'))
          : ListView(
              children: [
                if (active.isNotEmpty) const _SectionHeader('Active'),
                for (final job in active)
                  _DownloadTile(
                    job: job,
                    onCancel: () => ref
                        .read(downloadsControlsProvider)
                        .cancelActive(job.uuidId),
                  ),
                if (queued.isNotEmpty) const _SectionHeader('Queued'),
                for (final job in queued)
                  _DownloadTile(
                    job: job,
                    onCancel: () => ref
                        .read(downloadsControlsProvider)
                        .cancelQueued(job.uuidId),
                  ),
                if (finished.isNotEmpty) const _SectionHeader('Finished'),
                for (final job in finished)
                  _DownloadTile(job: job, onCancel: null),
              ],
            ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(title, style: theme.textTheme.titleSmall),
    );
  }
}

/// A failed download's line (a fixed sentence, never
/// the failure's own text, which stays on the job's status).
const downloadJobFailedMessage = "Couldn't download this track.";

class _DownloadTile extends StatelessWidget {
  final DownloadJob job;
  final VoidCallback? onCancel;

  const _DownloadTile({required this.job, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final artistPart = job.artist ?? '';
    final status = job.status;
    final sizePart = status is Completed ? formatBytes(status.sizeBytes) : null;
    final refusalSentence = status is Failed ? status.serverSentence : null;
    final subtitle = status is Failed
        ? (status.serverSentence ?? downloadJobFailedMessage)
        : [artistPart, sizePart].where((s) => s != null && s.isNotEmpty).join(' \u2022 ');

    // "Original" of a codec this device can't play downloads transcoded.
    final quality = job.unsupportedCodec == null
        ? job.quality
        : '${job.quality} (this device can’t play ${job.unsupportedCodec})';
    return ListTile(
      title: Text(trackTitleOrUnknown(job.title), maxLines: 1, overflow: TextOverflow.ellipsis),
      // The server's sentence says who has to act, so it wraps and is never
      // cut; the quality goes on its own line below it.
      subtitle: refusalSentence != null
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(refusalSentence),
                Text('Quality: $quality'),
              ],
            )
          : subtitle.isEmpty
              ? Text('Quality: $quality')
              : Text(
                  '$subtitle • $quality',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
      isThreeLine: refusalSentence != null,
      trailing: switch (status) {
        Active(:final progress) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 80,
                child: LinearProgressIndicator(
                  value: progress > 0 ? progress : null,
                ),
              ),
              if (onCancel != null)
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: onCancel,
                  tooltip: 'Cancel',
                ),
            ],
          ),
        Queued() => onCancel != null
            ? IconButton(
                icon: const Icon(Icons.close),
                onPressed: onCancel,
                tooltip: 'Cancel',
              )
            : const Icon(Icons.schedule),
        Completed() => Icon(Icons.check_circle, color: colors.primary),
        Failed() => Icon(Icons.error_outline, color: colors.error),
      },
    );
  }
}
