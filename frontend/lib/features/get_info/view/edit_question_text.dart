import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/edit_issue_text.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// What the person is asked, and below it what the answer is about: the tracks
/// that changed, or what a merge does.
class EditQuestionText extends StatelessWidget {
  const EditQuestionText(
    this.question, {
    super.key,
    required this.merge,
    required this.onReadMergeAgain,
  });

  final EditQuestion question;

  /// Null for a conflict.
  final QueuedMerge? merge;

  final VoidCallback onReadMergeAgain;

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
          children: _parts(context, layout),
        ),
      ),
    ),
  );

  List<Widget> _parts(BuildContext context, OsmlLayout layout) {
    Widget paragraph(String text, {OsmlColor ink = .text}) =>
        _paragraph(context, layout, text, ink: ink);
    return switch (question) {
      EditConflict() && final conflict => [
        paragraph(editQuestionText(conflict)),
        if (changedTracksText(conflict) case final changed?) ...[
          paragraph(changed),
          BulletList(changedTrackLines(conflict)),
        ],
      ],
      MergeQuestion(:final newName) when merge is MergeNotNeeded => [
        paragraph(mergeNotNeededText(newName)),
      ],
      MergeQuestion(:final name) => [
        paragraph(editQuestionText(question)),
        if (merge case MergeRead(:final preview)) ...[
          paragraph(artistMergeText(name, preview)),
          if (preview.renamedAlbums.isNotEmpty) ...[
            paragraph(renamedAlbumsText),
            BulletList(preview.renamedAlbums.map(renamedAlbumText)),
          ],
        ],
        if (merge is MergeUnread)
          StatusLine.failed(
            mergeUnreadMessage,
            action: (label: 'Try again', onTap: onReadMergeAgain),
          ),
        paragraph(mergeCannotBeUndoneText, ink: .error),
      ],
    };
  }

  static Widget _paragraph(
    BuildContext context,
    OsmlLayout layout,
    String text, {
    required OsmlColor ink,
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
