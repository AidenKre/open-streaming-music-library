import 'package:flutter/widgets.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/edit_issue_text.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// What the person is asked, and below it what the answer is about: the tracks
/// that changed, or what a merge does.
class EditQuestionText extends StatelessWidget {
  const EditQuestionText(this.question, {super.key, required this.merge});

  final EditQuestion question;

  /// Null while it is not known, and for a conflict.
  final ArtistMergePreview? merge;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: OsmlLayoutBuilder(
      builder: (context, layout) => Padding(
        padding: EdgeInsets.only(
          top: layout.responsive(compact: 5, medium: 0),
          bottom: layout.responsive(compact: 58, medium: 80),
        ),
        child: Column(
          crossAxisAlignment: .stretch,
          spacing: 12,
          children: [
            _paragraph(context, layout, editQuestionText(question)),
            ...switch (question) {
              EditConflict() && final conflict => [
                if (changedTracksText(conflict) case final changed?) ...[
                  _paragraph(context, layout, changed),
                  BulletList(changedTrackLines(conflict)),
                ],
              ],
              MergeQuestion(:final name) => [
                if (merge case final merge?) ...[
                  _paragraph(context, layout, artistMergeText(name, merge)),
                  if (merge.renamedAlbums.isNotEmpty) ...[
                    _paragraph(context, layout, renamedAlbumsText),
                    BulletList(merge.renamedAlbums.map(renamedAlbumText)),
                  ],
                ],
                _paragraph(
                  context,
                  layout,
                  mergeCannotBeUndoneText,
                  ink: .error,
                ),
              ],
            },
          ],
        ),
      ),
    ),
  );

  static Widget _paragraph(
    BuildContext context,
    OsmlLayout layout,
    String text, {
    OsmlColor ink = .text,
  }) {
    final style = context.osml.type(.body);
    final lineHeight = layout.responsive(compact: 21.0, medium: 22.0);
    return Text(
      text,
      style: style.copyWith(
        color: context.osml.color(ink),
        height: lineHeight / style.fontSize!,
      ),
    );
  }
}

/// [lines] below each other, each after a dot.
class BulletList extends StatelessWidget {
  const BulletList(this.lines, {super.key});

  final Iterable<String> lines;

  @override
  Widget build(BuildContext context) => Text(
    [for (final line in lines) '${ValueLine.bullet}$line'].join('\n'),
    semanticsLabel: lines.join('\n'),
    style: context.osml
        .type(.detail)
        .copyWith(color: context.osml.color(.textMuted)),
  );
}
