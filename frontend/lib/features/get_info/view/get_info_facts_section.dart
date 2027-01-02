import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/view/get_info_measures.dart';
import 'package:frontend/features/get_info/view/get_info_words.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/section.dart';

/// 'Info': what is known of the audio and the files, a line each.
class GetInfoFactsSection extends StatelessWidget {
  const GetInfoFactsSection(this.lines, {super.key, required this.measures});

  final List<FactLine> lines;

  final GetInfoMeasures measures;

  @override
  Widget build(BuildContext context) {
    // Between two values that do not fit beside their labels.
    final gap = context.osml.space(.xs);
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        const Section('Info'),
        SizedBox(height: context.osml.space(.xxs)),
        for (final (label, value) in lines)
          Padding(
            padding: EdgeInsets.only(
              left: context.osml.space(.xxs),
              top: gap,
              bottom: gap,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: measures.factHeight - 2 * gap,
              ),
              child: ValueLine(label: label, value: value),
            ),
          ),
      ],
    );
  }
}
