import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/ranking_row.dart';
import 'package:frontend/features/stats/view/stats_controls.dart';
import 'package:frontend/features/stats/view/stats_measures.dart';
import 'package:frontend/features/stats/view/stats_picker_opener.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/told_when_built.dart';
import 'package:frontend/ui/design/toner_patch.dart';

/// The whole ranking of the tracks, artists or albums of a period, with Play
/// and Shuffle above it.
///
/// The frames and the buttons of the period are those of the statistics page.
class RankingPage extends ConsumerWidget {
  const RankingPage(this.destination, {super.key});

  final OpenRanking destination;

  /// How many rows before the end the next ones are asked for.
  static const _rowsAhead = 10;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(rankingStateProvider(destination));
    final commands = ref.watch(rankingCommandsProvider(destination));
    return OsmlLayoutBuilder(
      builder: (_, layout) => LayoutBuilder(
        builder: (_, page) => PageTemplate(
          PageSpec(
            title: PageTitle(state.title, lineBelow: state.summary),
            exit: .back,
            tonerPatch: layout.atLeast(.wide)
                ? const TonerPatch(slide: Size(6, 3))
                : null,
            refresh: RefreshButton(
              enabled: state.canRefresh,
              onRefresh: commands.pressRefresh,
            ),
            listValue: (state.frame, state.period?.title),
            awaitsList: switch (state.status) {
              LoadingStatus() || ErrorStatus() => true,
              EmptyStatus() || ReadyStatus() => false,
            },
            body: _bodyOf(
              context,
              state,
              commands,
              StatsMeasures.of(layout, width: page.maxWidth),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _bodyOf(
    BuildContext context,
    RankingState state,
    RankingCommands commands,
    StatsMeasures measures,
  ) => [
    SliverToBoxAdapter(
      child: StatsPickerOpener(
        state: rankingStateProvider(destination),
        commands: rankingCommandsProvider(destination),
        measures: measures,
        builder: (buttonsKey) => StatsControls(
          state,
          commands,
          measures: measures,
          buttonsKey: buttonsKey,
          hasLineInHeader: true,
        ),
      ),
    ),
    PageState(
      status: state.status,
      loading: const LoadingLook(shape: .rows),
      // No state of the page has an action.
      onAction: (_) {},
      onTryAgain: commands.retry,
      slivers: [
        _playRow(context, state, commands, measures),
        _rows(state, commands),
        ListEnd(status: state.moreStatus, onTryAgain: commands.retry),
      ],
    ),
  ];

  static Widget _playRow(
    BuildContext context,
    RankingState state,
    RankingCommands commands,
    StatsMeasures measures,
  ) => SliverPadding(
    padding: EdgeInsets.fromLTRB(
      measures.left,
      context.osml.space(.md),
      measures.right,
      context.osml.space(.sm),
    ),
    sliver: SliverToBoxAdapter(
      child: PlayShuffleRow(
        enabled: state.canPlay,
        disabledBecause: state.playOffReason,
        isBusy: state.isBusy,
        onPlay: commands.pressPlay,
        onShuffle: commands.pressShuffle,
      ),
    ),
  );

  static Widget _rows(RankingState state, RankingCommands commands) {
    final rows = state.rows;
    final asking = state.moreStatus is LoadingStatus
        ? math.max(0, rows.length - _rowsAhead)
        : null;
    return SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (_, index) => ToldWhenBuilt(
        key: ValueKey(rows[index].id),
        onBuilt: index == asking ? commands.loadMore : null,
        child: RankingRowView(rows[index], commands),
      ),
    );
  }
}
