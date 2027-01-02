import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/edit_question_text.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/edit_issue_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/common/buttons_beside_texts.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/reason_line.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/small_title.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The edits below the heading of why each is there, as a sliver.
class EditIssueList extends StatelessWidget {
  const EditIssueList(this.state, this.commands, {super.key});

  final EditIssuesState state;
  final EditIssuesCommands commands;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: SliverPadding(
      padding: EdgeInsets.only(bottom: context.osml.space(.xl)),
      sliver: SliverMainAxisGroup(
        slivers: [
          for (final group in EditIssueGroup.values)
            ..._groupOf(context.osml, group, [
              for (final issue in state.issues)
                if (issue.group == group) issue,
            ]),
        ],
      ),
    ),
  );

  List<Widget> _groupOf(
    OsmlTokens osml,
    EditIssueGroup group,
    List<EditIssue> issues,
  ) => [
    if (issues.isNotEmpty) ...[
      SliverToBoxAdapter(child: Section(group.heading)),
      if (state.sendOffReason case final reason? when group == .unsaved)
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(top: osml.space(.sm)),
            child: ReasonLine(reason),
          ),
        ),
      rowsWithKeptFocus(
        issues,
        keyOf: (issue) => ValueKey(issue.entryId),
        rowOf: (issue) => Padding(
          padding: EdgeInsets.symmetric(vertical: osml.space(.sm)),
          child: _IssueRow(issue, buttons: _buttonsOf(issue)),
        ),
      ),
    ],
  ];

  List<Widget> _buttonsOf(EditIssue issue) {
    final id = issue.entryId;
    Button button(
      String label,
      void Function(int id) press, {
      bool enabled = true,
      bool isBusy = false,
    }) => Button(
      label: label,
      spokenLabel: '$label ${issue.name}',
      size: .low,
      enabled: enabled,
      isBusy: isBusy,
      onTap: () => press(id),
    );
    return switch (issue) {
      EditConflict() => [
        button('Keep mine', commands.pressKeepMine),
        button('Take server', commands.pressTakeServer),
      ],
      MergeQuestion() => [button('Review', commands.pressReview)],
      RejectedEdit() => [button('Dismiss', commands.pressDismiss)],
      UnsavedEdit() => [
        button(
          'Try again',
          commands.pressTryAgain,
          enabled: state.sendOffReason == null,
          isBusy: state.sending.contains(id),
        ),
      ],
    };
  }
}

/// What an edit is about, why it is listed, and its [buttons].
class _IssueRow extends StatelessWidget {
  const _IssueRow(this.issue, {required this.buttons});

  final EditIssue issue;
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final trackCount = issue.trackCount;
    final facts = joinKnownFacts([
      issue.artist,
      if (trackCount != null) MediaKind.tracks.countLine(trackCount),
    ]);
    Widget line(String text, {required bool isMuted}) => Text(
      text,
      style: osml
          .type(.detail)
          .copyWith(color: osml.color(isMuted ? .textMuted : .text)),
    );
    return ButtonsBesideTexts(
      place: (
        leastTexts: 230,
        gap: 12,
        textsEnd: 0,
        belowTexts: 6,
        isInMiddle: false,
      ),
      texts: Column(
        mainAxisSize: .min,
        crossAxisAlignment: .stretch,
        spacing: 2,
        children: [
          SmallTitle(issue.name),
          if (facts != null) line(facts, isMuted: true),
          line(editIssueMessage(issue), isMuted: false),
          if (issue case EditConflict(:final changedCount) && final conflict
              when changedCount > 0)
            BulletList(changedTrackLines(conflict)),
        ],
      ),
      buttons: buttons,
    );
  }
}
