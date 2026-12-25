import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/pending_edit_display.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:riverpod/riverpod.dart';

/// The unsent edits in conflict or refused, and what they ask.
final editsToAnswerActivityProvider = Provider<List<ActivityItem>>((ref) {
  final counts = ref.watch(pendingEditCountsProvider).value;
  if (counts == null || counts.conflicted + counts.rejected == 0) {
    return const [];
  }
  final questions = ref.watch(editQuestionsProvider).value ?? const [];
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
      detail: questions.isEmpty ? null : questions.join('\n'),
      destination: const OpenEditConflict(),
      endedTitle: 'No edit needs an answer',
      isWork: false,
      problemCount: counts.conflicted + counts.rejected,
    ),
  ];
});

/// The unsent edits that need no answer. While the server says what they wait
/// for, its admin has to act: only then is the item a warning and opens them.
final waitingEditsActivityProvider = Provider<List<ActivityItem>>((ref) {
  final pending = ref.watch(pendingEditCountsProvider).value?.pending ?? 0;
  if (pending == 0) return const [];
  final sentences = ref.watch(waitingEditSentencesProvider).value ?? const [];
  return [
    ActivityItem(
      id: 'edit:waiting',
      kind: ActivityKind.waitingEdits,
      severity: sentences.isEmpty
          ? ActivitySeverity.info
          : ActivitySeverity.warning,
      title: pendingEditsSummary(pending: pending, conflicted: 0, rejected: 0),
      detail: sentences.isEmpty ? null : sentences.join('\n'),
      destination: sentences.isEmpty ? null : const OpenEditConflict(),
      endedTitle: 'No edit is waiting',
      isWork: false,
    ),
  ];
});
