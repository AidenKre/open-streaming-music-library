import 'package:flutter/widgets.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/features/recently_added/view/recently_added_words.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/common/downloaded_chip.dart';
import 'package:frontend/ui/common/order_button.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/head_above_list.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/tab_strip.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// What stands above the rows: the tabs, the order of the shown one and the
/// Downloaded filter, Play and Shuffle for all of it, and the line of the sync.
///
/// On a wide page the order and the filter stand at the right of the tabs, or
/// below them where there is no room. All is always the newest first, so it has
/// no order to choose.
class RecentlyAddedHead extends StatelessWidget {
  const RecentlyAddedHead(
    this.state,
    this.commands, {
    super.key,
    required this.isWide,
  });

  final RecentlyAddedState state;
  final RecentlyAddedCommands commands;
  final bool isWide;

  static const _side = 14.0;
  static const _leftOnWide = 48.0;
  static const _rightOnWide = 64.0;

  /// The strip cuts at its ends what the frames draw outside the tabs.
  static const _besideTabsOnWide = 8.0;
  static const _aboveOnWide = 16.5;

  /// The targets of the tabs reach above what is drawn of them.
  static const _tabsHigher = 2.0;
  static const _belowTabs = 8.0;
  static const _abovePlayRow = 7.0;
  static const _abovePlayRowOnWide = 10.0;
  static const _belowPlayRowOnWide = 11.0;

  /// Between the order and the filter, and between two lines of the tools.
  static const _gap = 12.0;

  bool get _hasPlayRow =>
      state.status is LoadingStatus || state.status is ReadyStatus;

  @override
  Widget build(BuildContext context) => HeadAboveList(
    child: Column(
      crossAxisAlignment: .stretch,
      children: [
        if (isWide) ...[
          const SizedBox(height: _aboveOnWide),
          Padding(
            padding: const EdgeInsets.only(
              left: _leftOnWide - _besideTabsOnWide,
              right: _rightOnWide,
            ),
            child: Wrap(
              alignment: .spaceBetween,
              spacing: _gap,
              runSpacing: _gap,
              children: [_tabsAsWideAsTheyAre, _orderAndFilter],
            ),
          ),
        ] else ...[
          PulledUp(
            by: _tabsHigher,
            child: _tabs(margin: _side),
          ),
          const SizedBox(height: _belowTabs),
          _inMargins(_orderAndFilter),
        ],
        if (_hasPlayRow) ...[
          SizedBox(height: isWide ? _abovePlayRowOnWide : _abovePlayRow),
          _inMargins(_playRow),
          if (isWide) const SizedBox(height: _belowPlayRowOnWide),
        ],
        _inMargins(
          SyncLineView(
            line: state.syncLine,
            onTryAgain: commands.pressRefresh,
            onOpenSettings: commands.pressSettings,
          ),
        ),
      ],
    ),
  );

  Widget _inMargins(Widget child) => Padding(
    padding: isWide
        ? const EdgeInsets.only(left: _leftOnWide, right: _rightOnWide)
        : const EdgeInsets.symmetric(horizontal: _side),
    child: child,
  );

  /// The values are records because All has no kind.
  TabStrip<(MediaKind?,)> _tabs({required double margin}) => TabStrip(
    tabs: [
      const StripTab((null,), label: 'All'),
      for (final kind in MediaKind.values)
        StripTab((kind,), label: kind.tabLabel),
    ],
    chosen: (state.tab,),
    look: .framed,
    margin: margin,
    onChosen: (tab) => commands.pressTab(tab.$1),
  );

  Widget get _tabsAsWideAsTheyAre {
    final tabs = _tabs(margin: _besideTabsOnWide);
    return OsmlTextScaleCap(
      child: OsmlLayoutBuilder(
        builder: (context, layout) => ConstrainedBox(
          constraints: BoxConstraints(maxWidth: tabs.widthAt(context, layout)),
          child: tabs,
        ),
      ),
    );
  }

  Widget get _orderAndFilter => Wrap(
    alignment: isWide ? .end : .spaceBetween,
    crossAxisAlignment: .center,
    spacing: _gap,
    runSpacing: _gap,
    children: [
      if (state.content case RecentlyAddedList(:final sorts, :final sort))
        OrderButton(
          sorts: sorts,
          chosen: sort,
          isWide: isWide,
          saysSort: true,
          isRoomy: true,
          onChosen: commands.chooseSort,
        ),
      DownloadedChip(
        isOn: state.isDownloadedOnly,
        onTap: commands.pressDownloaded,
      ),
    ],
  );

  Widget get _playRow {
    final what = (state.tab ?? MediaKind.tracks).tabLabel.toLowerCase();
    return PlayShuffleRow(
      playLabel: 'Play $what',
      shuffleLabel: 'Shuffle $what',
      enabled: state.canPlay,
      disabledBecause: state.playOffReason,
      isBusy: state.isBusy,
      onPlay: commands.pressPlayAll,
      onShuffle: commands.pressShuffleAll,
    );
  }
}
