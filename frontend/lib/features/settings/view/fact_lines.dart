import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/common/value_line.dart';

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
