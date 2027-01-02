import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/edit_issue_list.dart';
import 'package:frontend/features/get_info/view/edit_question_text.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/edit_issue_text.dart';
import 'package:frontend/ui/common/panel_while_open.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// Opens the edits that need the person over the page.
void openEditIssues(BuildContext context, WidgetRef ref) => openPanelWhile(
  context,
  ref,
  state: editIssuesStateProvider,
  isOpen: (state) => state.isOpen,
  route: () => PanelRoute(
    area: PageFrameScope.panelAreaOf(context),
    builder: (_) => const EditIssuesSheet(),
  ),
  onDismissed: () => ref.read(editIssuesCommandsProvider).close(),
);

/// The edits in conflict, rejected or not saved by the server, each with what
/// can be done about it. A question that is the only one stands alone.
class EditIssuesSheet extends ConsumerWidget {
  const EditIssuesSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(editIssuesStateProvider);
    final commands = ref.watch(editIssuesCommandsProvider);
    return switch (state) {
      EditIssuesState(:final asked?) => Sheet(
        name: editQuestionName(
          asked,
          mergesNothing: state.merge is MergeNotNeeded,
        ),
        width: .medium,
        buttons: _answers(asked, state.merge, commands),
        child: EditQuestionText(
          asked,
          merge: state.merge,
          onReadMergeAgain: commands.pressReadMergeAgain,
        ),
      ),
      EditIssuesState(status: ReadyStatus()) => Sheet.sliver(
        name: editIssuesName,
        width: .medium,
        buttons: [_leave(state, commands)],
        sliver: EditIssueList(state, commands),
      ),
      EditIssuesState(:final status) => Sheet(
        name: editIssuesName,
        width: .medium,
        buttons: [_leave(state, commands)],
        child: OsmlTextScaleCap(
          child: Padding(
            padding: EdgeInsets.only(bottom: context.osml.space(.xl)),
            child: _StatusText(status, onTryAgain: commands.retry),
          ),
        ),
      ),
    };
  }

  static List<Widget> _answers(
    EditQuestion asked,
    QueuedMerge? merge,
    EditIssuesCommands commands,
  ) {
    final later = _FootButton(
      'Decide later',
      leastWidth: 157,
      onTap: commands.pressDecideLater,
    );
    return switch (asked) {
      EditConflict(:final entryId) => [
        later,
        _FootButton(
          'Take server',
          leastWidth: 147,
          onTap: () => commands.pressTakeServer(entryId),
        ),
        _FootButton(
          'Keep mine',
          leastWidth: 129,
          kind: .primary,
          onTap: () => commands.pressKeepMine(entryId),
        ),
      ],
      MergeQuestion() => [
        later,
        _FootButton('Discard rename', onTap: commands.pressDiscardRename),
        if (merge is MergeNotNeeded)
          _FootButton(
            'Rename artist',
            kind: .primary,
            onTap: commands.pressMerge,
          )
        else
          _FootButton(
            'Merge artists',
            kind: .destructive,
            enabled: merge is MergeRead,
            onTap: commands.pressMerge,
          ),
      ],
    };
  }

  static Widget _leave(EditIssuesState state, EditIssuesCommands commands) =>
      state.issues.any((issue) => issue is EditQuestion)
      ? _FootButton('Decide later', onTap: commands.pressDecideLater)
      : _FootButton('Close', onTap: commands.close);
}

/// A button at the foot of the sheet, 48 pixels high.
class _FootButton extends StatelessWidget {
  const _FootButton(
    this.label, {
    this.leastWidth = 0,
    this.kind = .outlined,
    this.enabled = true,
    required this.onTap,
  });

  final String label;

  /// Where it stands beside others.
  final double leastWidth;
  final ButtonKind kind;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(minWidth: leastWidth, minHeight: 48),
    child: Button(label: label, kind: kind, enabled: enabled, onTap: onTap),
  );
}

/// What stands in the place of the list.
class _StatusText extends StatelessWidget {
  const _StatusText(this.status, {required this.onTryAgain});

  final LoadStatus status;
  final VoidCallback onTryAgain;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return Semantics(
      container: true,
      liveRegion: true,
      child: switch (status) {
        ErrorStatus(:final message, :final canRetry) => StatusLine.failed(
          message,
          action: canRetry ? (label: 'Try again', onTap: onTryAgain) : null,
        ),
        EmptyStatus(:final message?) => Text(
          message,
          style: osml.type(.body).copyWith(color: osml.color(.textMuted)),
        ),
        _ => const StatusLine.running('Loading your edits…'),
      },
    );
  }
}
