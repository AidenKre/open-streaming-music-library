import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/album/view/album_compact_head.dart';
import 'package:frontend/features/album/view/album_facts.dart';
import 'package:frontend/features/album/view/album_head_parts.dart';
import 'package:frontend/features/album/view/album_tracks.dart';
import 'package:frontend/features/album/view/album_wide_body.dart';
import 'package:frontend/features/album/view/least_scroll_height.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/toner_patch.dart';

/// The page of [album]: its cover, facts and buttons, and its tracks. While
/// there is nothing of it to show, only Back stands above what the state says:
/// that it loads, that it could not be read, with 'Try again', or that it has
/// left the library.
///
/// On a wide layout the cover, two lines of facts and 'Go to artist' stand in a
/// column at the left, which stays while the rest scrolls. At the right are
/// 'Library · Album' with the name of the tab, the title and the artist, then
/// the buttons, of which Play, Shuffle, 'Play next', '+ Queue' and '...' wrap
/// together where they do not fit on one line. On any narrower layout all of it
/// is one column, with one line of facts, and 'Play next', '+ Queue' and 'Go to
/// artist' are only in the menu of '...'. There the slim head takes over once
/// the line 'Tracks · 11' has come up to it.
///
/// - Play, Shuffle, 'Play next' and '+ Queue' are off while the state cannot
///   play, and the reason stands below them where the state has one. A screen
///   reader calls the first two 'Play album' and 'Shuffle album', and '...'
///   'More actions'.
/// - 'Download album' is there only while the state offers it. '4 of 11 on this
///   device' is there with and without it.
/// - Refresh stands left of Select, also in the slim head, and is off while the
///   state cannot refresh.
/// - While the state is busy, no button that plays, queues or downloads takes a
///   press, and each shows it.
///
/// What the sync says stands above the tracks. A track has the marks of its
/// row, and Download only where its row offers it. 'Play next' and '+ Queue'
/// come to a wide row that is hovered or has the focus, where the track can
/// play. More tracks are asked for before the last one is reached, and what the
/// state says of them stands after it.
///
/// A fact, a number, a length or an artist that is not known is left out.
class AlbumPage extends ConsumerWidget {
  const AlbumPage({super.key, required this.album});

  final AlbumScope album;

  /// The key of the row of the track [id].
  static Key rowKey(String id) => ValueKey('album.row.$id');

  /// The rows of a wide page are closer together than others.
  static const _wideRowHeight = 44.0;

  /// The room at the sides of the rows, whose ground reaches a little past what
  /// stands above them. A compact row has margins of its own.
  static const _besideMediumRows = 10.0;

  /// The slim head is at least so high.
  static const _underSlimHead = 110.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(albumStateProvider(album));
    final commands = ref.watch(albumCommandsProvider(album));
    return OsmlLayoutBuilder(
      builder: (_, layout) =>
          PageTemplate(_specOf(state, commands, layout: layout)),
    );
  }

  PageSpec _specOf(
    AlbumState state,
    AlbumCommands commands, {
    required OsmlLayout layout,
  }) {
    final isWide = layout.atLeast(.wide);
    final header = state.status is ReadyStatus ? state.header : null;
    final slimHeader = isWide ? null : header;
    return PageSpec(
      exit: .back,
      tonerPatch: isWide ? null : const TonerPatch(),
      refresh: slimHeader == null ? null : state.refreshButton(commands),
      refreshPlace: .besideSelect,
      headerEnd: slimHeader == null
          ? null
          : AlbumCompactHead(state, header: slimHeader, commands: commands),
      slimHead: slimHeader == null
          ? null
          : PageSlimHead(
              title: slimHeader.title,
              secondLine: slimHeader.artist,
              cover: Cover(slimHeader.coverArtId),
              listLine: slimHeader.trackLine,
              select: state.selectButton(commands),
            ),
      awaitsList: switch (state.status) {
        LoadingStatus() || ErrorStatus() => true,
        EmptyStatus() || ReadyStatus() => false,
      },
      body: [
        PageState(
          status: state.status,
          loading: const LoadingLook(shape: .rows),
          // No state of an album has an action.
          onAction: (_) {},
          onTryAgain: commands.retry,
          slivers: [
            if (header != null)
              if (isWide)
                AlbumWideBody(
                  state,
                  header: header,
                  commands: commands,
                  aboveTracks: _syncLine(state, commands),
                  tracks: _tracks(state, commands, rowHeight: _wideRowHeight),
                )
              else
                ..._narrowBody(
                  state,
                  commands,
                  besideRows: layout.responsive(
                    compact: 0,
                    medium: _besideMediumRows,
                  ),
                ),
          ],
        ),
      ],
    );
  }

  Widget _syncLine(AlbumState state, AlbumCommands commands) => SyncLineView(
    line: state.syncLine,
    onTryAgain: commands.pressRefresh,
    onOpenSettings: commands.pressSettings,
  );

  List<Widget> _narrowBody(
    AlbumState state,
    AlbumCommands commands, {
    required double besideRows,
  }) => [
    LeastScrollHeight(
      covered: _underSlimHead,
      sliver: SliverMainAxisGroup(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.only(
              left: albumCompactLeft,
              right: albumCompactRight,
            ),
            sliver: SliverToBoxAdapter(child: _syncLine(state, commands)),
          ),
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: besideRows),
            sliver: SliverMainAxisGroup(
              slivers: _tracks(state, commands, rowHeight: null),
            ),
          ),
        ],
      ),
    ),
  ];

  List<Widget> _tracks(
    AlbumState state,
    AlbumCommands commands, {
    required double? rowHeight,
  }) => [
    AlbumTracks(state, keyOf: rowKey, rowHeight: rowHeight, commands: commands),
    ListEnd(status: state.moreStatus, onTryAgain: commands.retry),
  ];
}
