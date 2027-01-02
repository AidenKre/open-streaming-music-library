import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/features/duplicates/view/duplicates_measures.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tab_strip.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// What stands above the pair: the filter, on wide after the number of pairs,
/// what failed, and what the scan found.
class DuplicatesHead extends StatelessWidget {
  const DuplicatesHead(
    this.state,
    this.commands, {
    super.key,
    required this.measures,
  });

  final DuplicatesState state;
  final DuplicatesCommands commands;
  final DuplicatesMeasures measures;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(
      left: measures.headLeft,
      right: measures.headRight,
    ),
    child: Column(
      crossAxisAlignment: .stretch,
      children: [
        measures == .wide ? _wideLine(context) : _filter(),
        SyncLineView(
          line: state.syncLine,
          onTryAgain: commands.pressRefresh,
          onOpenSettings: commands.pressSettings,
        ),
        ..._scanLines(context),
        if (measures == .wide) SizedBox(height: context.osml.space(.xs)),
      ],
    ),
  );

  /// The number of open pairs and the filter.
  Widget _wideLine(BuildContext context) {
    final osml = context.osml;
    final words = switch (state.openCount) {
      null => 'A preview pauses your music',
      final count => [
        '${countText(count, '1 pair', 'pairs')} to review',
        'a preview pauses your music',
      ].join(RowWords.betweenFacts),
    };
    return Row(
      children: [
        Expanded(
          child: Text(
            words,
            style: osml.type(.body).copyWith(color: osml.color(.textMuted)),
          ),
        ),
        _wideFilter(),
      ],
    );
  }

  Widget _wideFilter() => OsmlTextScaleCap(
    child: OsmlLayoutBuilder(
      builder: (context, layout) {
        final strip = _filter();
        return SizedBox(
          width: math.max(
            DuplicatesMeasures.filterWidth,
            strip.widthAt(context, layout),
          ),
          child: strip,
        );
      },
    ),
  );

  TabStrip<DuplicatePairStatus> _filter() => TabStrip(
    look: .framed,
    isRoomy: true,
    margin: 0,
    tabs: [
      for (final status in DuplicatePairStatus.values)
        StripTab(status, label: _tabLabel(status)),
    ],
    chosen: state.filter,
    onChosen: commands.setFilter,
  );

  /// 'Open 2', and 'Open' while the number is not known.
  String _tabLabel(DuplicatePairStatus status) {
    final count = switch (status) {
      DuplicatePairStatus.open => state.openCount,
      DuplicatePairStatus.dismissed => state.dismissedCount,
    };
    return [status.label, if (count != null) formatCount(count)].join(' ');
  }

  List<Widget> _scanLines(BuildContext context) {
    final osml = context.osml;
    final header = state.header;
    return [
      for (final line in [
        ?header?.toolMissing,
        ?header?.scanLine,
        ...?header?.notes,
        ?header?.outcome,
      ])
        Padding(
          padding: EdgeInsets.fromLTRB(
            DuplicatesMeasures.textIndent,
            osml.space(.xs),
            0,
            osml.space(.xs),
          ),
          child: Text(
            line,
            style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
          ),
        ),
      // Where the pairs could not be read either, that says why.
      if (state.summaryStatus case ErrorStatus(
        :final message,
        :final canRetry,
      ) when state.status is! ErrorStatus)
        StatusLine.failed(
          message,
          action: canRetry ? (label: 'Try again', onTap: commands.retry) : null,
        ),
    ];
  }
}
