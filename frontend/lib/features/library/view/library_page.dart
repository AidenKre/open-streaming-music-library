import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/features/library/view/library_albums.dart';
import 'package:frontend/features/library/view/library_artists.dart';
import 'package:frontend/features/library/view/library_head_buttons.dart';
import 'package:frontend/features/library/view/library_sort_and_filter.dart';
import 'package:frontend/features/library/view/library_words.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/common/list_search.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/head_above_list.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/select_button.dart';
import 'package:frontend/ui/design/tab_strip.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The Library page: LIBRARY with its four tabs, what searches, orders and
/// narrows the shown one, and the list of that.
///
/// The head scrolls away with the list. On compact its first line has Shuffle
/// library and Settings, and its last one how much the shown list holds. On a
/// wide layout the numbers of all four lists stand below the tabs. The refresh
/// button stands left of Select, which is off: nothing can be selected here.
///
/// Play and Shuffle for the whole shown list stand first in the body, while the
/// list loads and while it has rows. A screen reader hears what they are for:
/// 'Play albums' and 'Shuffle albums'. The line of the sync follows, and then
/// the rows, or what the state says in their place. The rows of artists and
/// albums are drawn; the tabs Singles and Tracks have no rows.
///
/// Another tab, order, search text or filter shows the page from its top.
class LibraryPage extends ConsumerWidget {
  const LibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(libraryStateProvider);
    final commands = ref.watch(libraryCommandsProvider);
    final hasBell = PageFrameScope.bellOf(context) != null;
    return OsmlLayoutBuilder(
      builder: (_, layout) => PageTemplate(
        _specOf(state, commands, layout: layout, hasBell: hasBell),
      ),
    );
  }

  PageSpec _specOf(
    LibraryState state,
    LibraryCommands commands, {
    required OsmlLayout layout,
    required bool hasBell,
  }) {
    final isWide = layout.atLeast(.wide);
    return PageSpec(
      title: PageTitle(
        'Library',
        lineBelow: isWide ? state.allCountsLine : state.shownCountLine,
      ),
      headerButtons: [
        if (!isWide) ...[
          if (state.shuffleLibrary case final shuffle?)
            CompactShuffleButton(
              shuffle,
              showsWord: !hasBell || layout.atLeast(.medium),
              onTap: commands.pressShuffleLibrary,
            ),
          SettingsSignButton(onTap: commands.pressSettings),
        ],
      ],
      refresh: RefreshButton(
        enabled: state.canRefresh,
        onRefresh: () async => commands.pressRefresh(),
      ),
      refreshPlace: .besideSelect,
      tools: _toolsOf(state, commands, isWide: isWide),
      select: SelectButton(isSelecting: false, enabled: false, onTap: () {}),
      listValue: (
        state.tab,
        state.sort,
        state.searchText,
        state.isDownloadedOnly,
      ),
      awaitsList: switch (state.status) {
        LoadingStatus() || ErrorStatus() => true,
        EmptyStatus() || ReadyStatus() => false,
      },
      body: [
        _LibraryListHead(state, commands, isWide: isWide),
        PageState(
          status: state.status,
          loading: LoadingLook(shape: state.tab == .albums ? .covers : .rows),
          // No state of the library has an action.
          onAction: (_) {},
          onTryAgain: commands.retry,
          slivers: _rowsOf(state, commands, isWide: isWide),
        ),
      ],
    );
  }

  PageTools _toolsOf(
    LibraryState state,
    LibraryCommands commands, {
    required bool isWide,
  }) => PageTools(
    tabs: _LibraryTabs(state.tab, isWide: isWide, onChosen: commands.pressTab),
    search: ListSearch(
      hint: state.tab.searchHint,
      searchText: state.searchText,
      isWide: isWide,
      onChanged: commands.changeSearchText,
      onSubmit: commands.submitSearchText,
      onClear: commands.clearSearchText,
    ),
    sort: LibrarySortAndFilter(state, commands, isWide: isWide),
  );

  List<Widget> _rowsOf(
    LibraryState state,
    LibraryCommands commands, {
    required bool isWide,
  }) {
    final rows = switch (state.tab) {
      .artists => LibraryArtists(state, commands, isWide: isWide),
      .albums => LibraryAlbums(state, commands),
      .singles || .tracks => null,
    };
    if (rows == null) return const [];
    return [
      rows,
      ListEnd(status: state.moreStatus, onTryAgain: commands.retry),
    ];
  }
}

/// The tabs. On a wide page they leave the room beside them to the title and
/// the search.
class _LibraryTabs extends StatelessWidget {
  const _LibraryTabs(
    this.chosen, {
    required this.isWide,
    required this.onChosen,
  });

  final MediaKind chosen;
  final bool isWide;
  final ValueChanged<MediaKind> onChosen;

  @override
  Widget build(BuildContext context) {
    final strip = TabStrip(
      tabs: [
        for (final tab in MediaKind.values) StripTab(tab, label: tab.tabLabel),
      ],
      chosen: chosen,
      margin: 0,
      onChosen: onChosen,
    );
    if (!isWide) return strip;
    return OsmlTextScaleCap(
      child: OsmlLayoutBuilder(
        builder: (context, layout) => ConstrainedBox(
          constraints: BoxConstraints(maxWidth: strip.widthAt(context, layout)),
          child: strip,
        ),
      ),
    );
  }
}

/// What stands above the rows of the shown list: Play and Shuffle for all of
/// it, and the line of the sync.
class _LibraryListHead extends StatelessWidget {
  const _LibraryListHead(this.state, this.commands, {required this.isWide});

  final LibraryState state;
  final LibraryCommands commands;
  final bool isWide;

  /// Below Play and Shuffle.
  static const _beforeRows = 14.0;
  static const _beforeRowsOnWide = 22.0;

  @override
  Widget build(BuildContext context) {
    final side = isWide ? 40.0 : 16.0;
    return HeadAboveList(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: side),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            if (state.status is LoadingStatus || state.status is ReadyStatus)
              Padding(
                padding: EdgeInsets.only(
                  top: context.osml.space(.sm),
                  bottom: isWide ? _beforeRowsOnWide : _beforeRows,
                ),
                child: _playRow,
              ),
            SyncLineView(
              line: state.syncLine,
              onTryAgain: commands.pressRefresh,
              onOpenSettings: commands.pressSettings,
            ),
          ],
        ),
      ),
    );
  }

  Widget get _playRow {
    final items = state.tab.tabLabel.toLowerCase();
    return PlayShuffleRow(
      playLabel: 'Play $items',
      shuffleLabel: 'Shuffle $items',
      enabled: state.canPlay,
      disabledBecause: state.playOffReason,
      isBusy: state.isBusy,
      onPlay: commands.pressPlayAll,
      onShuffle: commands.pressShuffleAll,
    );
  }
}
