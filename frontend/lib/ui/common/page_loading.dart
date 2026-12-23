import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/tape.dart';

import 'crop_marks.dart';
import 'page_state.dart';
import 'progress_glint.dart';

/// Where the parts of a page that loads stand.
typedef _Measures = ({
  double side,
  double top,
  double aboveShimmer,
  int rows,
  _CoverMeasures covers,
});

/// The covers begin [_CoverMeasures.inset] further in than the line, for their
/// crop marks, and may end that much closer to the edge.
typedef _CoverMeasures = ({double inset, double end, double size, double gap});

const _Measures _onCompact = (
  side: 18,
  top: 18,
  aboveShimmer: 30,
  rows: 5,
  covers: (inset: 4, end: 18, size: 102, gap: 22),
);
const _Measures _onWide = (
  side: 40,
  top: 36,
  aboveShimmer: 46,
  rows: 3,
  covers: (inset: 6, end: 34, size: 150, gap: 25),
);

/// A page that loads, as [PageState] describes it.
class PageLoading extends StatelessWidget {
  const PageLoading({super.key, required this.status, required this.look});

  final LoadingStatus status;
  final LoadingLook look;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final isWide = layout.atLeast(.wide);
      final measures = isWide ? _onWide : _onCompact;
      final osml = context.osml;
      Widget inMargins(Widget child) => Padding(
        padding: EdgeInsets.symmetric(horizontal: measures.side),
        child: child,
      );

      return Column(
        crossAxisAlignment: .stretch,
        children: [
          SizedBox(height: measures.top),
          inMargins(_Progress(status, label: look.label, isWide: isWide)),
          if (look.shape != .none) SizedBox(height: measures.aboveShimmer),
          switch (look.shape) {
            .none => const SizedBox.shrink(),
            .covers => ShimmerGroup(child: _Covers(measures)),
            .rows => ShimmerGroup(
              child: inMargins(
                Column(
                  children: [
                    for (var row = 0; row < measures.rows; row++)
                      RowShimmer(seed: row),
                  ],
                ),
              ),
            ),
          },
          if (look.sentence case final sentence?) ...[
            SizedBox(height: osml.space(.lg)),
            inMargins(
              Text(
                sentence,
                style: osml
                    .type(isWide ? .body : .detail)
                    .copyWith(color: osml.color(.textMuted)),
              ),
            ),
          ],
          SizedBox(height: osml.space(.xl)),
        ],
      );
    },
  );
}

/// What loads and how far it is, over the line that shows it.
class _Progress extends StatelessWidget {
  const _Progress(this.status, {required this.label, required this.isWide});

  final LoadingStatus status;
  final String label;
  final bool isWide;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    // The line speaks it.
    final name = ExcludeSemantics(
      child: Text(
        label,
        style: osml
            .type(isWide ? .title : .body)
            .copyWith(color: osml.color(.text), fontWeight: FontWeight.w600),
      ),
    );
    final count = switch (status) {
      LoadingStatus(:final done?, :final total?) => Text(
        '${formatCount(done)} of ${formatCount(total)} tracks',
        style: osml
            .type(isWide ? .body : .detail)
            .copyWith(color: osml.color(.textMuted)),
      ),
      _ => null,
    };

    return Column(
      crossAxisAlignment: .stretch,
      children: [
        if (isWide)
          Row(
            mainAxisAlignment: .spaceBetween,
            spacing: osml.space(.md),
            children: [
              Flexible(child: name),
              if (count != null) Flexible(child: count),
            ],
          )
        else ...[
          name,
          if (count != null) ...[const SizedBox(height: 3.5), count],
        ],
        SizedBox(height: isWide ? 9.5 : 3.5),
        ProgressGlint(
          // The line looks otherwise once the progress is known, and the glint
          // begins with it.
          key: ValueKey(_part == null),
          child: ProgressBar(label: label, value: _part, look: .typed),
        ),
      ],
    );
  }

  /// Null while it is unknown, and where there is nothing to load.
  double? get _part => switch (status) {
    LoadingStatus(:final done?, :final total?) when total > 0 => done / total,
    _ => null,
  };
}

/// As many places of covers as fit side by side, with the lines for their
/// names.
class _Covers extends StatelessWidget {
  const _Covers(this.measures);

  final _Measures measures;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final (:inset, :end, :size, :gap) = measures.covers;
      final left = measures.side + inset;
      final room = constraints.maxWidth - left - end;
      return Padding(
        padding: EdgeInsets.only(left: left),
        child: Row(
          spacing: gap,
          children: [
            for (var i = 0; i < (room + gap) ~/ (size + gap); i++)
              SizedBox(
                width: size,
                child: Column(
                  children: [
                    Tape.onLoadingCover(
                      ink: .borderStrong,
                      seed: i,
                      child: CropMarks(
                        outside: 3,
                        child: SizedBox.square(
                          dimension: size,
                          child: CoverShimmer(seed: i),
                        ),
                      ),
                    ),
                    const SizedBox(height: 13),
                    NameShimmer(seed: i),
                  ],
                ),
              ),
          ],
        ),
      );
    },
  );
}
