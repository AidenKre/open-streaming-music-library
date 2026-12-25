import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/features/recently_added/view/recently_added_head.dart';
import 'package:frontend/features/recently_added/view/recently_added_list_rows.dart';
import 'package:frontend/features/recently_added/view/recently_added_overview_sections.dart';
import 'package:frontend/features/recently_added/view/recently_added_words.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';

/// The page of what was added lately, opened on [tab], or on All when that is
/// null.
///
/// All shows the first artists, albums, singles and tracks, each under a
/// heading with 'See all', which goes to the tab of that kind. A kind that has
/// none is left out. A tab lists all of its kind, in the order that its button
/// names.
///
/// Play and Shuffle are for the shown list, on All for the list of tracks. They
/// stand under the tabs while the list loads and while it has rows.
class RecentlyAddedPage extends ConsumerWidget {
  const RecentlyAddedPage({super.key, this.tab, this.downloadedOnly = false});

  final MediaKind? tab;

  /// Whether the page opens with its Downloaded filter on.
  final bool downloadedOnly;

  /// The key of the row, card or tile of the item [id] in the list of [kind]. A
  /// single stands in two lists of All.
  static Key rowKey(MediaKind kind, String id) =>
      ValueKey('recently_added.${kind.name}.$id');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = (tab: tab, downloadedOnly: downloadedOnly);
    final state = ref.watch(recentlyAddedStateProvider(page));
    final commands = ref.watch(recentlyAddedCommandsProvider(page));
    return OsmlLayoutBuilder(
      builder: (_, layout) =>
          PageTemplate(_specOf(state, commands, isWide: layout.atLeast(.wide))),
    );
  }

  PageSpec _specOf(
    RecentlyAddedState state,
    RecentlyAddedCommands commands, {
    required bool isWide,
  }) => PageSpec(
    title: PageTitle('Recently added', lineBelow: state.line),
    exit: .back,
    refresh: RefreshButton(
      enabled: state.canRefresh,
      onRefresh: () async => commands.pressRefresh(),
    ),
    listValue: (
      state.tab,
      switch (state.content) {
        RecentlyAddedOverview() => null,
        RecentlyAddedList(:final sort) => sort,
      },
      state.isDownloadedOnly,
    ),
    awaitsList: switch (state.status) {
      LoadingStatus() || ErrorStatus() => true,
      EmptyStatus() || ReadyStatus() => false,
    },
    body: [
      RecentlyAddedHead(state, commands, isWide: isWide),
      PageState(
        status: state.status,
        loading: const LoadingLook(shape: .rows),
        // No state of the page has an action.
        onAction: (_) {},
        onTryAgain: commands.retry,
        slivers: [
          switch (state.content) {
            final RecentlyAddedOverview overview => SliverToBoxAdapter(
              child: RecentlyAddedOverviewSections(
                state,
                overview,
                commands,
                isWide: isWide,
                keyOf: rowKey,
              ),
            ),
            final RecentlyAddedList list => RecentlyAddedListRows(
              state,
              list,
              commands,
              isWide: isWide,
              keyOf: rowKey,
            ),
          },
          ListEnd(status: state.moreStatus, onTryAgain: commands.retry),
        ],
      ),
    ],
  );
}
