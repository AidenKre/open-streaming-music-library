import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/pending_edit_display.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:riverpod/riverpod.dart';

/// The unsent edits in conflict or refused.
final editsToAnswerActivityProvider = Provider<List<ActivityItem>>((ref) {
  final counts = ref.watch(pendingEditCountsProvider).value;
  if (counts == null || counts.conflicted + counts.rejected == 0) {
    return const [];
  }
  return [
    ActivityItem(
      id: 'edit:unanswered',
      kind: ActivityKind.editsToAnswer,
      severity: ActivitySeverity.error,
      title: pendingEditsSummary(
        pending: 0,
        conflicted: counts.conflicted,
        rejected: counts.rejected,
      ),
      destination: const OpenEditConflict(),
      endedTitle: 'No edit needs an answer',
      isWork: false,
    ),
  ];
});

/// The unsent edits that go out by themselves. The item opens the edits only
/// while the server says what they wait for; there is nothing else to see.
final waitingEditsActivityProvider = Provider<List<ActivityItem>>((ref) {
  final pending = ref.watch(pendingEditCountsProvider).value?.pending ?? 0;
  if (pending == 0) return const [];
  final sentences = ref.watch(waitingEditSentencesProvider).value ?? const [];
  return [
    ActivityItem(
      id: 'edit:waiting',
      kind: ActivityKind.waitingEdits,
      severity: ActivitySeverity.info,
      title: pendingEditsSummary(pending: pending, conflicted: 0, rejected: 0),
      detail: sentences.isEmpty ? null : sentences.join('\n'),
      destination: sentences.isEmpty ? null : const OpenEditConflict(),
      endedTitle: 'No edit is waiting',
      isWork: false,
    ),
  ];
});
