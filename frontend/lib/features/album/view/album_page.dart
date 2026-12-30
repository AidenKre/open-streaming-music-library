import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/album/view/album_compact_head.dart';
import 'package:frontend/features/album/view/album_facts.dart';
import 'package:frontend/features/album/view/album_head_parts.dart';
import 'package:frontend/features/album/view/album_select_bar.dart';
import 'package:frontend/features/album/view/album_tracks.dart';
import 'package:frontend/features/album/view/album_wide_body.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/select_bar.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/toner_patch.dart';

/// The page of [album]: its cover, facts and buttons, and its tracks. While
/// there is nothing of it to show, only Back stands above what the state says.
///
/// On a wide layout the column with the cover stays while the rest scrolls. A
/// fact, a number, a length or an artist that is not known is left out.
///
/// The buttons for the downloads follow how many of the tracks are on the
/// device: Download album while one is missing and the device is online, Delete
/// downloads while one is there.
///
/// In select mode the buttons of the header that play or download are gone,
/// each row has a tick box, and a [SelectBar] stands in the bottom slot of the
/// page.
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
          : _slimHead(state, slimHeader, commands),
      bottomSlot: _selectBar(state, header, commands, isWide: isWide),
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
                _narrowBody(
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

  Widget? _selectBar(
    AlbumState state,
    AlbumHeader? header,
    AlbumCommands commands, {
    required bool isWide,
  }) => switch ((header, state.selection)) {
    (final header?, final selection?) => AlbumSelectBar(
      state,
      header,
      selection,
      commands,
      isWide: isWide,
    ),
    _ => null,
  };

  PageSlimHead _slimHead(
    AlbumState state,
    AlbumHeader header,
    AlbumCommands commands,
  ) => PageSlimHead(
    title: header.title,
    secondLine: header.artist,
    cover: Cover(header.coverArtId),
    listLine: header.trackLine,
    select: state.selectButton(commands),
  );

  Widget _syncLine(AlbumState state, AlbumCommands commands) => SyncLineView(
    line: state.syncLine,
    onTryAgain: commands.pressRefresh,
    onOpenSettings: commands.pressSettings,
  );

  Widget _narrowBody(
    AlbumState state,
    AlbumCommands commands, {
    required double besideRows,
  }) => SliverMainAxisGroup(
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
  );

  List<Widget> _tracks(
    AlbumState state,
    AlbumCommands commands, {
    required double? rowHeight,
  }) => [
    AlbumTracks(state, keyOf: rowKey, rowHeight: rowHeight, commands: commands),
    ListEnd(status: state.moreStatus, onTryAgain: commands.retry),
  ];
}
