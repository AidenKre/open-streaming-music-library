import 'package:flutter/widgets.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// What the review says above the page: of the sync, of the last action and the
/// last file, and of the file on screen.
class ReviewMessages extends StatelessWidget {
  const ReviewMessages(this.state, this.commands, {super.key});

  final UploadReviewState state;
  final UploadReviewCommands commands;

  @override
  Widget build(BuildContext context) {
    final file = state.file;
    final outcome = state.outcome;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: context.osml.space(.lg)),
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          SyncLineView(
            line: state.syncLine,
            onTryAgain: () async => commands.pressRefresh(),
            onOpenSettings: commands.pressSettings,
          ),
          if (state.notice case final notice?)
            StatusLine.failed(
              notice,
              action: (label: 'Dismiss', onTap: commands.dismissNotice),
            ),
          if (outcome != null)
            _withButton(
              context,
              outcome.text,
              label: 'View track',
              onTap: switch (outcome.trackUuid) {
                null => null,
                final uuid => () => commands.pressViewTrack(uuid),
              },
            ),
          if (state.hasNewFiles)
            _withButton(
              context,
              'More files are ready for review.',
              label: 'Show them',
              onTap: commands.pressShowNewFiles,
            ),
          // The panel of a late duplicate says what is wrong.
          if (file != null && file.conflict == null)
            if (file.errorText case final text?) StatusLine.running(text),
        ],
      ),
    );
  }

  /// A line with a button at its right end, for what has not failed.
  Widget _withButton(
    BuildContext context,
    String message, {
    required String label,
    required VoidCallback? onTap,
  }) => Row(
    spacing: context.osml.space(.md),
    children: [
      Expanded(child: StatusLine.running(message)),
      if (onTap != null) Button(label: label, kind: .textOnly, onTap: onTap),
    ],
  );
}

/// What the check for duplicates says of the file on screen and of the upload,
/// at the end of the page.
class ReviewFacts extends StatelessWidget {
  const ReviewFacts(this.state, {super.key});

  final UploadReviewState state;

  @override
  Widget build(BuildContext context) {
    final file = state.file!;
    final isAsked = file.isEditable || file.isImporting || state.isSending;
    final duplicates = file.duplicates;
    final summary = state.duplicateSummary;
    final style = context.osml
        .type(.detail)
        .copyWith(color: context.osml.color(.textMuted));
    return Column(
      crossAxisAlignment: .stretch,
      spacing: context.osml.space(.xs),
      children: [
        for (final line in [
          if (isAsked) ...[
            if (duplicates.banners.isNotEmpty)
              if (duplicates.thisFile case final facts?) 'This file: $facts',
            ?duplicates.coverage,
            ...duplicates.notes,
          ],
          ?summary?.line,
          ...?summary?.footnotes,
        ])
          Text(line, style: style),
      ],
    );
  }
}
