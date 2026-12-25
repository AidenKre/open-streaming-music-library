import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/artist/view/artist_compact_overview.dart';
import 'package:frontend/features/artist/view/artist_full_list_body.dart';
import 'package:frontend/features/artist/view/artist_head_parts.dart';
import 'package:frontend/features/artist/view/artist_wide_head.dart';
import 'package:frontend/features/artist/view/artist_wide_releases.dart';
import 'package:frontend/features/artist/view/artist_words.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';

/// The page of [artist]: the overview with the first albums, singles and tracks
/// or, after a press on one of these headings, the full list of that section.
/// While there is nothing of the artist to show, only Back stands above what
/// the state says.
///
/// Play and Shuffle are for all that is shown: the artist, or the full list.
/// Back leads from a full list to the overview, to the place it was left at.
///
/// On compact the name of the artist stands beside Back in small letters, and
/// stays there while the page scrolls.
class ArtistPage extends ConsumerWidget {
  const ArtistPage({super.key, required this.artist});

  final ArtistScope artist;

  /// The key of the row or card of the item [id] in [section]. A single stands
  /// in two sections of the overview.
  static Key rowKey(ArtistSection section, String id) =>
      ValueKey('artist.${section.name}.$id');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(artistStateProvider(artist));
    final commands = ref.watch(artistCommandsProvider(artist));
    return OsmlLayoutBuilder(
      builder: (_, layout) =>
          PageTemplate(_specOf(state, commands, isWide: layout.atLeast(.wide))),
    );
  }

  PageSpec _specOf(
    ArtistState state,
    ArtistCommands commands, {
    required bool isWide,
  }) {
    final header = state.header;
    if (header == null) return _specWithoutArtist(state, commands);
    return switch (state.content) {
      final ArtistFullList list => _listSpec(
        state,
        header,
        list,
        commands,
        isWide: isWide,
      ),
      final ArtistOverview overview when state.status is ReadyStatus =>
        isWide
            ? _wideSpec(state, header, overview, commands)
            : _compactSpec(state, header, overview, commands),
      ArtistOverview() => _specWithoutArtist(state, commands),
    };
  }

  PageSpec _specWithoutArtist(ArtistState state, ArtistCommands commands) =>
      PageSpec(
        exit: .back,
        awaitsList: _awaitsList(state),
        body: [_pageState(state, commands)],
      );

  PageSpec _compactSpec(
    ArtistState state,
    ArtistHeader header,
    ArtistOverview overview,
    ArtistCommands commands,
  ) => PageSpec(
    title: PageTitle(header.name, kind: .small, isBesideExit: true),
    exit: .back,
    slimHead: PageSlimHead(title: header.name),
    body: [
      SliverToBoxAdapter(
        child: ArtistCompactOverview(
          state,
          header,
          overview,
          commands,
          keyOf: rowKey,
        ),
      ),
    ],
  );

  PageSpec _wideSpec(
    ArtistState state,
    ArtistHeader header,
    ArtistOverview overview,
    ArtistCommands commands,
  ) => PageSpec(
    exit: .back,
    headerEnd: ArtistWideHead(state, header, overview, commands, keyOf: rowKey),
    headerEndIsBesideExit: true,
    body: [
      SliverToBoxAdapter(
        child: ArtistWideReleases(
          state,
          header,
          overview,
          commands,
          keyOf: rowKey,
        ),
      ),
    ],
  );

  PageSpec _listSpec(
    ArtistState state,
    ArtistHeader header,
    ArtistFullList list,
    ArtistCommands commands, {
    required bool isWide,
  }) => PageSpec(
    title: PageTitle(
      list.section.label,
      lineBelow: header.lineOf(list, isWide: isWide),
    ),
    exit: .back,
    onBack: commands.pressBack,
    refresh: state.refreshButton(commands),
    slimHead: PageSlimHead(title: list.section.label),
    listValue: (list.section, list.sort),
    awaitsList: _awaitsList(state),
    body: [
      ArtistListHead(state, list, commands, isWide: isWide),
      _pageState(
        state,
        commands,
        shape: list.section == .albums ? .covers : .rows,
        slivers: [
          ArtistListRows(state, list, commands, isWide: isWide, keyOf: rowKey),
          ListEnd(status: list.moreStatus, onTryAgain: commands.retry),
        ],
      ),
    ],
  );

  bool _awaitsList(ArtistState state) => switch (state.status) {
    LoadingStatus() || ErrorStatus() => true,
    EmptyStatus() || ReadyStatus() => false,
  };

  PageState _pageState(
    ArtistState state,
    ArtistCommands commands, {
    LoadingShape shape = .rows,
    List<Widget> slivers = const [],
  }) => PageState(
    status: state.status,
    loading: LoadingLook(shape: shape),
    // No state of an artist has an action.
    onAction: (_) {},
    onTryAgain: commands.retry,
    slivers: slivers,
  );
}
