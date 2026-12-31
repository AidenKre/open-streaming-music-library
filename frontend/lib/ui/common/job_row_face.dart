import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/keeps_focus_within.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/typed_width.dart';

import 'buttons_beside_texts.dart';
import 'job_row.dart';
import 'job_row_details.dart';
import 'job_row_words.dart';
import 'row_words.dart';

/// How a [JobRow] is drawn. The row speaks for all of it but the buttons.
class JobRowFace extends StatelessWidget {
  const JobRowFace(this.row, {super.key, required this.isWide});

  final JobRow row;
  final bool isWide;

  /// How far the texts and lines of a compact row stay inside it.
  double get _inset => isWide ? 0 : 2;

  bool get _hasSignInDetails =>
      !isWide && row.cover != null && row.status != null;

  bool get _hasLineAtBottom => !isWide && row.progress != null;

  /// From the title alone, as the details change while a job runs.
  int get _ruleSeed => row.title.codeUnits.fold(0, (sum, unit) => sum + unit);

  @override
  Widget build(BuildContext context) => KeepsFocusWithin(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (row.cover case final cover?)
          ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(2, 2, 12, 0),
              child: SizedBox.square(dimension: 40, child: cover),
            ),
          )
        else
          SizedBox(width: _inset),
        if (row.status case final status? when !_hasSignInDetails)
          _signColumn(context, status),
        Expanded(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Padding(
                padding: EdgeInsets.only(bottom: isWide ? 12 : 0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _textsAndButtons(context),
                    if (_hasLineAtBottom)
                      Padding(
                        padding: EdgeInsets.only(right: _inset),
                        child: _progressLine(),
                      ),
                  ],
                ),
              ),
              if (!_hasLineAtBottom)
                Positioned(
                  left: 0,
                  right: _inset,
                  bottom: isWide ? 6 : -4,
                  child: Rule(seed: _ruleSeed),
                ),
            ],
          ),
        ),
      ],
    ),
  );

  /// The sign beside both lines of the texts.
  Widget _signColumn(BuildContext context, JobStatus status) =>
      ExcludeSemantics(
        child: Container(
          width: 30 - (row.cover == null ? _inset : 0),
          height: 36 * textScaleOf(context),
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: 16,
            child: Center(
              child: Sign(
                status.sign,
                label: status.word,
                size: .large,
                ink: status.ink,
              ),
            ),
          ),
        ),
      );

  /// Before the percent of a wide row.
  static const _percentGap = 32.0;

  Widget _textsAndButtons(BuildContext context) {
    final percent = row.percent;
    final percentSpan = percent == null
        ? null
        : RowWords.spanOf(context.osml, [RowWord(percent)]);
    final besidePercent = isWide && percentSpan != null
        ? _percentGap + typedWidth(context, percentSpan)
        : 0.0;
    return ButtonsBesideTexts(
      place: (
        leastTexts: 160 + besidePercent,
        gap: isWide ? 8 : 6,
        textsEnd: _inset,
        belowTexts: isWide && row.progress != null ? 6 : 10,
        isInMiddle: !isWide,
      ),
      texts: ExcludeSemantics(
        child: isWide
            ? _wideTexts(context, percentSpan)
            : _texts(context, percentSpan),
      ),
      buttons: [
        // The focus of a button that goes must not come to the next one.
        for (final button in row.buttons)
          KeyedSubtree(key: ValueKey(button.label), child: button),
      ],
    );
  }

  Widget _wideTexts(BuildContext context, TextSpan? percent) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(child: _texts(context, null)),
      if (percent != null)
        Container(
          height: 44,
          padding: const EdgeInsets.only(left: _percentGap),
          alignment: Alignment.center,
          child: Text.rich(percent),
        ),
    ],
  );

  /// The lines of text, [percent] at the end of the first one, and the progress
  /// line of a wide row.
  Widget _texts(BuildContext context, TextSpan? percent) => Padding(
    padding: const EdgeInsets.only(top: 3),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _title(context)),
            if (percent != null) ...[
              const SizedBox(width: 12),
              Text.rich(percent),
            ],
          ],
        ),
        const SizedBox(height: 2.5),
        JobRowDetails(row, hasSign: _hasSignInDetails),
        if (isWide && row.progress != null)
          Padding(
            padding: EdgeInsets.only(
              top: 5.5,
              right: row.percent == null ? 12 : 0,
            ),
            child: _progressLine(),
          ),
      ],
    ),
  );

  Widget _title(BuildContext context) {
    final osml = context.osml;
    return Text(
      row.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: osml
          .type(.body)
          .copyWith(
            color: osml.color(.text),
            fontWeight: const FontWeight(520),
          ),
    );
  }

  Widget _progressLine() => ExcludeSemantics(
    child: ProgressBar(label: row.title, value: row.progress?.part),
  );
}
