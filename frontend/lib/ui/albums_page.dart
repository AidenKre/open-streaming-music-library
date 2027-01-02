import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/mixins/cursor_pagination_mixin.dart';
import 'package:frontend/ui/mixins/root_browse_mixin.dart';
import 'package:frontend/ui/navigation/library_routes.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';
import 'package:frontend/ui/widgets/album_card.dart';
import 'package:frontend/ui/widgets/downloaded_only_badge.dart';
import 'package:frontend/ui/widgets/list_status_message.dart';

class AlbumsPage extends ConsumerStatefulWidget {
  /// Browse-all capability: every artist's albums with the Downloaded chip
  /// and album-only in-page search (`AlbumsBrowsePage`). Otherwise a grid
  /// without a chip, which narrows itself to downloads while offline.
  final bool browseAll;
  const AlbumsPage({super.key, this.browseAll = false});

  @override
  ConsumerState<AlbumsPage> createState() => _AlbumsPageState();
}

class _AlbumsPageState extends ConsumerState<AlbumsPage>
    with CursorPaginationMixin<AlbumUI>, RootBrowseMixin<AlbumsPage, AlbumUI> {
  @override
  final scrollController = ScrollController();

  @override
  int get pageSize => 30;

  @override
  void initState() {
    super.initState();
    if (widget.browseAll) initRootBrowse(type: ItemKind.album);
    initPagination();
  }

  @override
  void dispose() {
    disposeRootBrowse();
    disposePagination();
    scrollController.dispose();
    super.dispose();
  }

  @override
  Stream<List<AlbumUI>> watchPage({required int limit}) {
    final repo = ref.read(browseRepositoryProvider);
    return repo.watchAlbums(
      limit: limit,
      // Browse-all: the chip. A grid without one passes the
      // observed offline flag and the model narrows it.
      downloadedOnly: filters.downloaded,
      offline: !hasBrowseControls && ref.read(offlineModeProvider),
    );
  }

  @override
  Widget build(BuildContext context) {
    listenForBrowseChanges(refreshOnOfflineChange: true);
    final isOffline = ref.watch(offlineModeProvider);
    return Column(
      children: [
        if (hasBrowseControls)
          buildBrowseHeader(hintText: 'Search albums')
        else if (isOffline)
          const DownloadedOnlyBadge(),
        Expanded(
          child: isSearchMode
              ? buildSearchBody(
                  results: search.results.albums,
                  noun: 'albums',
                  // No controller: scrolling results must never reach the
                  // browse window's load-more listener.
                  builder: (albums) => _buildGrid(albums, showLoader: false),
                )
              : paginationFailedEmpty
              ? buildPaginationFailure()
              : showDownloadedEmpty
              ? const ListStatusMessage('No downloaded albums yet.')
              : _buildGrid(
                  paginatedItems,
                  showLoader: paginationHasTrailing,
                  controller: scrollController,
                ),
        ),
      ],
    );
  }

  /// The album grid: browse mode ([paginatedItems], trailing loader while
  /// [hasMore]) or a capped search snapshot.
  Widget _buildGrid(
    List<AlbumUI> albums, {
    required bool showLoader,
    ScrollController? controller,
  }) {
    return GridView.builder(
      controller: controller,
      scrollCacheExtent: coverScrollCacheExtent,
      // Ends above what the frame lays over it.
      padding: ShellChromeInsets.padEnd(context, const EdgeInsets.all(8)),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 200,
        childAspectRatio: 0.75,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
      ),
      itemCount: albums.length + (showLoader ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= albums.length) {
          return buildPaginationTrailing();
        }
        final album = albums[index];
        return AlbumCard(
          album: album,
          onTap: () => openAlbumDetail(context, album),
        );
      },
    );
  }
}
