import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/features/recently_played/view/played_full_list.dart';
import 'package:frontend/features/recently_played/view/played_overview.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/common/downloaded_chip.dart';
import 'package:frontend/ui/common/list_head.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';

/// What was played, the newest first: the overview with the first artists,
/// albums, singles and tracks, or everything of one kind.
///
/// Below the title stand the Downloaded chip, Play and Shuffle for all the
/// lists stand for, and the line of the sync while it has something to say.
/// Refresh stands right after the title.
///
/// The overview is titled 'Recently played', on compact with 'Everything you
/// played, newest first' below. Its sections stand under each other on compact;
/// on a wide layout the tracks stand at the left and the others at the right.
/// Each section shows as many as have room, on compact at most five tracks. The
/// words under a cover have one line each. No cover has a play button. A list
/// without rows says so under its heading and has no 'See all >'. Where lists
/// that have rows could not be renewed, one line above the sections says so.
///
/// The page of one kind is titled 'Artists', 'Albums', 'Singles' or 'Tracks',
/// with 'Recently played, newest first' below. Artists, albums and singles
/// stand in a grid of covers, tracks in a list.
///
/// A screen reader hears 'See all artists' for a 'See all >', 'Play recently
/// played' and 'Shuffle recently played' on the overview, and 'Play albums' and
/// 'Shuffle albums' on the page of the albums.
///
/// On a layout that is not compact a hovered item has Play next, + Queue and
/// '...'. An item of a section with covers has no '...' without a pointer.
class RecentlyPlayedPage extends ConsumerWidget {
  const RecentlyPlayedPage({super.key, required this.place});

  final RecentlyPlayedPagePlace place;

  /// The key of the row or cover of the item [id] in the list of [kind]. An
  /// artist and an album can have the same id, and a single is in two lists.
  static Key rowKey(MediaKind kind, String id) =>
      ValueKey('recently_played.${kind.name}.$id');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(recentlyPlayedStateProvider(place));
    final commands = ref.watch(recentlyPlayedCommandsProvider(place));
    return OsmlLayoutBuilder(
      builder: (_, layout) =>
          PageTemplate(_specOf(state, commands, isWide: layout.atLeast(.wide))),
    );
  }

  PageSpec _specOf(
    RecentlyPlayedState state,
    RecentlyPlayedCommands commands, {
    required bool isWide,
  }) {
    final title = _titleOn(isWide: isWide);
    return PageSpec(
      title: title,
      exit: .back,
      refresh: RefreshButton(
        enabled: state.canRefresh,
        onRefresh: () async => commands.pressRefresh(),
      ),
      actions: [
        DownloadedChip(
          isOn: state.isDownloadedOnly,
          onTap: commands.pressDownloaded,
        ),
      ],
      slimHead: PageSlimHead(title: title.text),
      listValue: state.listValue,
      awaitsList: switch (state.status) {
        LoadingStatus() || ErrorStatus() => true,
        EmptyStatus() || ReadyStatus() => false,
      },
      body: [
        _headOf(state, commands),
        PageState(
          status: state.status,
          loading: LoadingLook(
            shape: switch (place) {
              RecentlyPlayedFullList(kind: .tracks) => .rows,
              RecentlyPlayedOverview() || RecentlyPlayedFullList() => .covers,
            },
          ),
          // No state of the page has an action.
          onAction: (_) {},
          onTryAgain: commands.retry,
          slivers: switch (place) {
            RecentlyPlayedOverview() => [
              SliverToBoxAdapter(
                child: PlayedOverview(
                  state,
                  commands,
                  isWide: isWide,
                  keyOf: rowKey,
                ),
              ),
            ],
            RecentlyPlayedFullList() => [
              PlayedFullList(
                state.lists.single,
                state,
                commands,
                isWide: isWide,
                keyOf: rowKey,
              ),
              ListEnd(
                status: state.lists.single.moreStatus,
                onTryAgain: commands.retry,
              ),
            ],
          },
        ),
      ],
    );
  }

  PageTitle _titleOn({required bool isWide}) => switch (place) {
    RecentlyPlayedOverview() => PageTitle(
      'Recently played',
      lineBelow: isWide ? null : 'Everything you played, newest first',
    ),
    RecentlyPlayedFullList(:final kind) => PageTitle(
      kind.tabLabel,
      lineBelow: 'Recently played, newest first',
    ),
  };

  /// What Play plays: 'Play albums'.
  String get _spokenItems => switch (place) {
    RecentlyPlayedOverview() => 'recently played',
    RecentlyPlayedFullList(:final kind) => kind.tabLabel.toLowerCase(),
  };

  ListHead _headOf(
    RecentlyPlayedState state,
    RecentlyPlayedCommands commands,
  ) => ListHead(
    playRow: switch (state.status) {
      LoadingStatus() || ReadyStatus() => PlayShuffleRow(
        playLabel: 'Play $_spokenItems',
        shuffleLabel: 'Shuffle $_spokenItems',
        enabled: state.canPlay,
        disabledBecause: state.playOffReason,
        isBusy: state.isBusy,
        onPlay: commands.pressPlay,
        onShuffle: commands.pressShuffle,
      ),
      EmptyStatus() || ErrorStatus() => null,
    },
    syncLine: SyncLineView(
      line: state.syncLine,
      onTryAgain: commands.pressRefresh,
      onOpenSettings: commands.pressSettings,
    ),
    notice: switch (_failedUpdateOf(state)) {
      null => null,
      ErrorStatus(:final message) => StatusLine.failed(
        message,
        action: (label: 'Try again', onTap: commands.retry),
      ),
    },
  );

  /// Why the first of the short sections with rows could not be renewed. A full
  /// list says so at its end.
  ErrorStatus? _failedUpdateOf(RecentlyPlayedState state) => switch (place) {
    RecentlyPlayedOverview() =>
      state.lists
          .where((list) => list.status is ReadyStatus)
          .map((list) => list.moreStatus)
          .whereType<ErrorStatus>()
          .firstOrNull,
    RecentlyPlayedFullList() => null,
  };
}
