import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/pending_edit_display.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';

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
        onTap: needsAttention
            ? () => askForDestination(context, const OpenEditConflict())
            : null,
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
