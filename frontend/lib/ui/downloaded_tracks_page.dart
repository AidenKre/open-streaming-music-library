import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/ui/mixins/cursor_pagination_mixin.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';
import 'package:frontend/ui/widgets/damaged_downloads_section.dart';
import 'package:frontend/ui/widgets/list_status_message.dart';
import 'package:frontend/ui/widgets/playback_notice.dart';
import 'package:frontend/ui/widgets/top_bar_actions.dart';
import 'package:frontend/ui/widgets/track_tile.dart';

final _downloads = ListQuery(
  kind: MediaKind.tracks,
  sort: LibrarySort.album,
  filter: LibraryFilter.downloaded,
);

class DownloadedTracksPage extends ConsumerStatefulWidget {
  const DownloadedTracksPage({super.key});

  @override
  ConsumerState<DownloadedTracksPage> createState() =>
      _DownloadedTracksPageState();
}

class _DownloadedTracksPageState extends ConsumerState<DownloadedTracksPage>
    with CursorPaginationMixin<TrackUI> {
  @override
  final scrollController = ScrollController();

  @override
  int get pageSize => 50;

  @override
  void initState() {
    super.initState();
    initPagination();
  }

  @override
  void dispose() {
    disposePagination();
    scrollController.dispose();
    super.dispose();
  }

  @override
  Stream<List<TrackUI>> watchPage({required int limit}) {
    final repo = ref.read(browseRepositoryProvider);
    return repo.watchTracks(limit: limit, downloadedOnly: true);
  }

  @override
  Widget build(BuildContext context) {
    final manager = ref.watch(downloadManagerListenableProvider);
    final statsAsync = ref.watch(downloadedStatsProvider);

    final header = statsAsync.maybeWhen(
      data: (stats) {
        if (stats.trackCount == 0) return const SizedBox.shrink();
        final label = [
          countText(stats.trackCount, '1 track', 'tracks'),
          if (stats.bytes case final bytes?) formatBytes(bytes),
        ].join(' \u2022 ');
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        );
      },
      orElse: () => const SizedBox.shrink(),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Downloaded'),
        actions: buildTopBarActions(context, ref),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const DamagedDownloadsSection(),
          header,
          Expanded(
            child: paginationFailedEmpty
                ? buildPaginationFailure()
                : paginationLoadedEmpty
                // Centred above what the frame lays over it.
                ? const ListStatusMessage('No downloaded tracks yet.')
                : ListView.builder(
                    controller: scrollController,
                    // Ends above what the frame lays over it.
                    padding: ShellChromeInsets.padEnd(context),
                    itemCount:
                        paginatedItems.length + (paginationHasTrailing ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= paginatedItems.length) {
                        return buildPaginationTrailing();
                      }
                      final track = paginatedItems[index];
                      final job = manager.state.jobs
                          .where((j) => j.uuidId == track.uuidId)
                          .firstOrNull;
                      Widget? trailing;
                      if (job != null) {
                        trailing = switch (job.status) {
                          Active(:final progress) => SizedBox(
                            width: 80,
                            child: LinearProgressIndicator(
                              value: progress > 0 ? progress : null,
                            ),
                          ),
                          Queued() => const Icon(Icons.schedule, size: 16),
                          Completed() || Failed() => null,
                        };
                      }
                      return LibraryTrackTile(
                        track: track,
                        trailing: trailing,
                        // The page's context, not the list item's.
                        onTap: () => showPlaybackOutcome(
                          this.context,
                          ref
                              .read(libraryActionsProvider)
                              .playFrom(_downloads, track),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
