import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

typedef _Measures = ({
  OsmlType leadStep,
  OsmlType rowStep,
  double aboveRows,
  double betweenRows,
  double bulletColumn,
  FontWeight bulletWeight,
});

const _bulletIndent = 6.0;

const _Measures _onCompact = (
  leadStep: .body,
  rowStep: .detail,
  aboveRows: 16,
  betweenRows: 12,
  bulletColumn: 24,
  bulletWeight: FontWeight.w800,
);

const _Measures _onWide = (
  leadStep: .title,
  rowStep: .body,
  aboveRows: 14,
  betweenRows: 25,
  bulletColumn: 32,
  bulletWeight: FontWeight.w400,
);

/// What a reset deletes: [lead] in the error ink, then each of [rows] behind a
/// bullet, a long one going on below its own words.
class DeletionRows extends StatelessWidget {
  const DeletionRows({super.key, required this.lead, required this.rows});

  final String lead;
  final List<String> rows;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final measures = layout.atLeast(.medium) ? _onWide : _onCompact;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            lead,
            style: context.osml
                .type(measures.leadStep)
                .copyWith(
                  color: context.osml.color(.error),
                  fontWeight: OsmlWeight.strong,
                ),
          ),
          SizedBox(height: measures.aboveRows),
          for (final (index, row) in rows.indexed)
            Padding(
              padding: EdgeInsets.only(
                top: index == 0 ? 0 : measures.betweenRows,
              ),
              child: _row(context, measures, row),
            ),
        ],
      );
    },
  );

  Widget _row(BuildContext context, _Measures measures, String words) {
    final style = context.osml
        .type(measures.rowStep)
        .copyWith(color: context.osml.color(.text));
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: measures.bulletColumn,
          child: Padding(
            padding: const EdgeInsets.only(left: _bulletIndent),
            child: Text(
              '·',
              style: style.copyWith(fontWeight: measures.bulletWeight),
            ),
          ),
        ),
        Expanded(child: Text(words, style: style)),
      ],
    );
  }
}
