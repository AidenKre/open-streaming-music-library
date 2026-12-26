import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/manage_library/deletions_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// One deletion, and below it what became of each of its tracks while it is
/// open.
class DeletionRowView extends ConsumerWidget {
  const DeletionRowView(
    this.row,
    this.commands, {
    super.key,
    required this.isReceipt,
    required this.onOpen,
  });

  final DeletionRow row;
  final DeletionsCommands commands;

  /// Whether its names are read by themselves, as `receiptNamesProvider` has
  /// them.
  final bool isReceipt;

  /// The tracks stand below the texts of the row, which begin after its sign.
  static const _beforeTexts = 30.0;

  /// Opens a deletion of the part that this is in.
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final names = isReceipt
        ? ref.watch(receiptNamesProvider(row.id))
        : row.namesText;
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        JobRow(
          title: [row.statusText, ?row.countText].join(RowWords.betweenFacts),
          details: [?names, ?row.reason, ?row.dateText],
          status: row.needsAttention
              ? .incomplete
              : row.isUnderWay
              ? .running
              : .done,
          buttons: [
            if (row.details == null)
              Button(label: 'Details', size: .low, onTap: () => onOpen(row.id))
            else
              Button(
                label: 'Hide',
                size: .low,
                onTap: () => commands.closeDetails(row.id),
              ),
            if (row.offersDismiss)
              Button(
                label: 'Dismiss',
                size: .low,
                onTap: () => commands.pressDismiss(row.id),
              ),
          ],
        ),
        if (row.details case final details?)
          Padding(
            padding: EdgeInsets.only(
              left: _beforeTexts,
              top: context.osml.space(.xs),
              bottom: context.osml.space(.md),
            ),
            child: _tracks(details),
          ),
      ],
    );
  }

  Widget _tracks(DeletionDetails details) => switch (details.status) {
    LoadingStatus() => const StatusLine.running('Loading…'),
    ErrorStatus(:final message, :final canRetry) => StatusLine.failed(
      message,
      action: canRetry
          ? (
              label: 'Try again',
              onTap: () => commands.pressDetailsTryAgain(row.id),
            )
          : null,
    ),
    EmptyStatus() || ReadyStatus() => Column(
      crossAxisAlignment: .start,
      spacing: 8,
      children: [for (final track in details.tracks) _TrackLines(track)],
    ),
  };
}

/// A track of a deletion: its title, and under it the artist and what became of
/// it. What is not known is left out.
class _TrackLines extends StatelessWidget {
  const _TrackLines(this.track);

  final DeletionTrack track;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final DeletionTrack(:title, :artist, :outcomeText, :wasNotDeleted) = track;
    final detail = osml.type(.detail).copyWith(color: osml.color(.textMuted));
    return Semantics(
      container: true,
      label: [?title, ?artist, ?outcomeText].join(', '),
      excludeSemantics: true,
      child: OsmlTextScaleCap(
        child: Column(
          crossAxisAlignment: .start,
          children: [
            if (title != null)
              Text(
                title,
                style: osml.type(.body).copyWith(color: osml.color(.text)),
              ),
            if (artist != null || outcomeText != null)
              Text.rich(
                TextSpan(
                  style: detail,
                  children: [
                    if (artist != null) TextSpan(text: artist),
                    if (artist != null && outcomeText != null)
                      const TextSpan(text: RowWords.betweenFacts),
                    if (outcomeText != null)
                      TextSpan(
                        text: outcomeText,
                        style: wasNotDeleted
                            ? detail.copyWith(color: osml.color(.warning))
                            : null,
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
