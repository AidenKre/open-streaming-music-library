import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/ui/edit_controller.dart';
import 'package:frontend/ui/widgets/edit_conflict_dialog.dart';

/// Opens the sheet that resolves edit conflicts and rejections, and says what
/// the waiting edits wait for.
void showEditIssues(BuildContext context) => unawaited(
  showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => const _OutboxIssuesList(),
  ),
);

/// Conflicts (keep-mine / take-server), rejections (reason + dismiss) and the
/// server's sentences of waiting edits in one sheet, driven by live outbox
/// streams.
class _OutboxIssuesList extends ConsumerWidget {
  const _OutboxIssuesList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conflicts = ref.watch(conflictedEditIssuesProvider).value ?? const [];
    final rejected = ref.watch(rejectedEditIssuesProvider).value ?? const [];
    final waiting =
        ref.watch(waitingEditSentencesProvider).value ?? const <String>[];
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
          for (final sentence in waiting)
            ListTile(leading: const Icon(Icons.sync), title: Text(sentence)),
          if (conflicts.isEmpty && rejected.isEmpty && waiting.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Nothing to review'),
            ),
        ],
      ),
    );
  }
}
