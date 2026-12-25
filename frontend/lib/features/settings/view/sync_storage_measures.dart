import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/layout.dart';

/// Where the parts of the page Sync & storage stand.
enum SyncStorageMeasures {
  compact(
    left: 16,
    top: 31.5,
    right: 14,
    beforeRow: 2,
    leastButton: 76,
    ruleIntoRow: 1.5,
    belowRule: 6.5,
    aboveSentences: 12,
    betweenSections: 8,
    aboveUsage: 4,
    afterUsage: 2,
    belowUsage: 12,
    beforeStorageLine: 2,
    afterLine: 4,
    belowStorage: 0,
    aboveSyncs: 4,
    aboveAlbums: 4,
    beforeMore: 4,
    betweenLines: 17,
  ),
  wide(
    left: 48,
    top: 44.5,
    right: 64,
    beforeRow: 0,
    leastButton: 0,
    ruleIntoRow: 6,
    belowRule: 7.5,
    aboveSentences: 12.5,
    betweenSections: 1.5,
    aboveUsage: 7,
    afterUsage: 0,
    belowUsage: 26,
    beforeStorageLine: 4,
    afterLine: 0,
    belowStorage: 10.5,
    aboveSyncs: 9,
    aboveAlbums: 5,
    beforeMore: 6,
    betweenLines: 25,
  );

  const SyncStorageMeasures({
    required this.left,
    required this.top,
    required this.right,
    required this.beforeRow,
    required this.leastButton,
    required this.ruleIntoRow,
    required this.belowRule,
    required this.aboveSentences,
    required this.betweenSections,
    required this.aboveUsage,
    required this.afterUsage,
    required this.belowUsage,
    required this.beforeStorageLine,
    required this.afterLine,
    required this.belowStorage,
    required this.aboveSyncs,
    required this.aboveAlbums,
    required this.beforeMore,
    required this.betweenLines,
  });

  factory SyncStorageMeasures.of(OsmlLayout layout) =>
      layout.responsive(compact: compact, wide: wide);

  /// The margins of the page.
  final double left;
  final double top;
  final double right;

  /// The room before the texts of a part.
  final double beforeRow;

  /// How wide the button of a part is at least.
  final double leastButton;

  /// How far the rule below a part reaches into its row, and the room below it.
  final double ruleIntoRow;
  final double belowRule;

  /// The room before the sentences, the details of a part and the last syncs.
  static const beforeText = 2.0;
  final double aboveSentences;
  final double betweenSections;

  /// The room around the storage of this device, below the heading.
  static const beforeUsage = 4.0;
  final double aboveUsage;
  final double afterUsage;
  final double belowUsage;

  /// The room before a value line about the storage, and after every one.
  final double beforeStorageLine;
  final double afterLine;
  final double belowStorage;

  /// The room between a heading and the first value line below it.
  final double aboveSyncs;
  final double aboveAlbums;

  /// The room before the number of further albums.
  final double beforeMore;

  /// The room between two value lines.
  final double betweenLines;
}

/// Lines of what is known, each with its name at the left.
class FactLines extends StatelessWidget {
  const FactLines(this.lines, {super.key, required this.betweenLines});

  final List<LabelledFacts> lines;
  final double betweenLines;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    spacing: betweenLines,
    children: [
      for (final line in lines)
        ValueLine(
          label: line.label,
          value: line.facts.join(RowWords.betweenFacts),
        ),
    ],
  );
}
