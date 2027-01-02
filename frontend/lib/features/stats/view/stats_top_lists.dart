import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// Where the top lists stand, with how close their lines are.
enum TopListsPlace {
  /// One below the other, on a narrow page.
  below(rowPitch: 36, rowsRaised: 5, betweenLists: 1),

  /// One below the other, beside a calendar.
  beside(rowPitch: 30, rowsRaised: 4, betweenLists: -6),

  /// Side by side, below a chart on a wide page.
  abreast(rowPitch: 44, rowsRaised: 9, betweenLists: 26);

  const TopListsPlace({
    required this.rowPitch,
    required this.rowsRaised,
    required this.betweenLists,
  });

  /// From one row to the next.
  final double rowPitch;

  /// How far the rows are raised into the empty room of their heading.
  final double rowsRaised;

  /// The room from one list to the next; less than none where the heading of
  /// the next one reaches up into the last row.
  final double betweenLists;
}

/// The top lists, each under its heading with See all.
class StatsTopLists extends StatelessWidget {
  const StatsTopLists(
    this.lists,
    this.commands, {
    super.key,
    required this.place,
  });

  final List<StatsTopList> lists;
  final StatsCommands commands;
  final TopListsPlace place;

  @override
  Widget build(BuildContext context) => switch (place) {
    .abreast => Row(
      crossAxisAlignment: .start,
      spacing: place.betweenLists,
      children: [for (final list in lists) Expanded(child: _list(list))],
    ),
    .below || .beside => Column(
      crossAxisAlignment: .stretch,
      children: [
        for (final (index, list) in lists.indexed)
          if (index == 0)
            _list(list)
          else if (place.betweenLists < 0)
            PulledUp(by: -place.betweenLists, child: _list(list))
          else
            Padding(
              padding: EdgeInsets.only(top: place.betweenLists),
              child: _list(list),
            ),
      ],
    ),
  };

  Widget _list(StatsTopList list) => Column(
    crossAxisAlignment: .stretch,
    mainAxisSize: .min,
    children: [
      Section(
        list.title,
        seeAll: (
          spokenLabel: 'See all ${list.title.toLowerCase()}',
          onTap: () => commands.pressSeeAll(list.kind),
        ),
        seeAllInk: .firstInk,
      ),
      PulledUp(
        by: place.rowsRaised,
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            for (final row in list.rows)
              _Row(list.kind, row, commands, pitch: place.rowPitch),
          ],
        ),
      ),
    ],
  );
}

class _Row extends StatelessWidget {
  const _Row(this.kind, this.row, this.commands, {required this.pitch});

  final ItemKind kind;
  final StatsRow row;
  final StatsCommands commands;
  final double pitch;

  @override
  Widget build(BuildContext context) {
    final height = pitch * math.max(1.0, textScaleOf(context));
    ValueChanged<Rect>? menu(
      void Function(ItemKind kind, String id, Rect anchor) command,
    ) => row.isGone ? null : (anchor) => command(kind, row.id, anchor);
    final line = ValueLine(
      number: row.rank,
      label: row.name,
      value: row.detail,
      shortValue: row.time,
      onTap: row.canTap ? () => commands.tapRow(kind, row.id) : null,
      onLongPress: menu(commands.longPressRow),
      onRightClick: menu(commands.rightClickRow),
      minHeight: height,
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: context.osml.space(.xxs)),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: height),
        child: Column(
          mainAxisAlignment: .center,
          mainAxisSize: .min,
          crossAxisAlignment: .stretch,
          children: [
            line,
            if (row.isGone)
              Text(
                rowGoneMessage,
                style: context.osml
                    .type(.detail)
                    .copyWith(color: context.osml.color(.textMuted)),
              ),
          ],
        ),
      ),
    );
  }
}
