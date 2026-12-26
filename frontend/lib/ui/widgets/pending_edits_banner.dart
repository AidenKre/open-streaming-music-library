import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frontend/models/pending_edit_display.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/ui/edit_controller.dart';
import 'package:frontend/ui/widgets/edit_conflict_dialog.dart';

/// Always-evaluated surface (visible online too — edits can be pending while
/// connected, mid-flush) showing the outbox state. Hidden when empty; shows
/// the pending count plus tappable conflict/rejection counts that open the
/// resolver sheet — a permanent rejection must be user-visible, not just a
/// silent revert (the "Saved" toast has already fired by the time it lands).
class PendingEditsBanner extends ConsumerWidget {
  const PendingEditsBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final counts = ref.watch(pendingEditCountsProvider).value;
    if (counts == null) return const SizedBox.shrink();
    final total = counts.pending + counts.conflicted + counts.rejected;
    if (total == 0) return const SizedBox.shrink();

    // The server's sentences of edits that wait on its admin: they will not
    // go away by themselves, so they read in the attention colours.
    final waiting =
        ref.watch(waitingEditSentencesProvider).value ?? const <String>[];
    final colors = Theme.of(context).colorScheme;
    final needsAttention = counts.conflicted > 0 || counts.rejected > 0;
    final attention = needsAttention || waiting.isNotEmpty;
    return Material(
      color: attention ? colors.errorContainer : colors.secondaryContainer,
      child: InkWell(
        onTap: needsAttention ? () => showEditIssues(context) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              Icon(
                attention ? Icons.sync_problem : Icons.sync,
                size: 18,
                color: attention
                    ? colors.onErrorContainer
                    : colors.onSecondaryContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      pendingEditsSummary(
                        pending: counts.pending,
                        conflicted: counts.conflicted,
                        rejected: counts.rejected,
                      ),
                    ),
                    for (final sentence in waiting) Text(sentence),
                  ],
                ),
              ),
              if (needsAttention) const Text('Review'),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens the sheet that resolves edit conflicts and rejections, and says what
/// the waiting edits wait for.
void showEditIssues(BuildContext context) => unawaited(
  showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => const _OutboxIssuesList(),
  ),
);

/// Conflicts (keep-mine / take-server), rejections (reason + dismiss) and the
/// waiting edits with the server's sentences (take-server for one track) in one
/// sheet, driven by live outbox streams.
class _OutboxIssuesList extends ConsumerWidget {
  const _OutboxIssuesList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conflicts = ref.watch(conflictedEditIssuesProvider).value ?? const [];
    final rejected = ref.watch(rejectedEditIssuesProvider).value ?? const [];
    final held = ref.watch(waitingEditIssuesProvider).value ?? const [];
    // Those of no edit that is listed by name, as of an album's.
    final waiting = [
      for (final sentence
          in ref.watch(waitingEditSentencesProvider).value ?? const <String>[])
        if (held.every((row) => row.rejectionReason != sentence)) sentence,
    ];
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (conflicts.isNotEmpty) ...[
            const ListTile(title: Text('Edit conflicts')),
            for (final row in conflicts)
              ListTile(
                leading: const Icon(Icons.sync_problem),
                title: Text(row.name),
                onTap: () async {
                  final choice = await showEditConflictDialog(
                    context,
                    trackLabel: row.name,
                  );
                  if (choice == null) return;
                  final edits = ref.read(editControlsProvider);
                  if (choice == ConflictResolution.keepMine) {
                    await edits.resolveKeepMine(row.entryId);
                  } else {
                    await edits.resolveTakeServer(row.entryId);
                  }
                },
              ),
          ],
          if (rejected.isNotEmpty) ...[
            const ListTile(title: Text('Rejected edits')),
            for (final row in rejected)
              ListTile(
                leading: const Icon(Icons.block),
                title: Text(row.name),
                subtitle: Text(row.rejectionReason ?? 'Rejected by the server'),
                trailing: TextButton(
                  onPressed: () => ref
                      .read(editControlsProvider)
                      .dismissRejected(row.entryId),
                  child: const Text('Dismiss'),
                ),
              ),
          ],
          for (final row in held)
            ListTile(
              leading: const Icon(Icons.sync),
              title: Text(row.name),
              subtitle: Text(row.rejectionReason!),
              trailing: TextButton(
                onPressed: () =>
                    ref.read(editControlsProvider).giveUpWaiting(row.entryId),
                child: const Text('Take server'),
              ),
            ),
          for (final sentence in waiting)
            ListTile(leading: const Icon(Icons.sync), title: Text(sentence)),
          if (conflicts.isEmpty &&
              rejected.isEmpty &&
              held.isEmpty &&
              waiting.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Nothing to review'),
            ),
        ],
      ),
    );
  }
}
