import 'dart:async';

import 'package:collection/collection.dart';
import 'package:frontend/features/get_info/viewmodel/edit_issues_commands.dart';
import 'package:frontend/features/get_info/viewmodel/edit_issues_state.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/edit_issue_text.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/artist_merge_preview.dart';
import 'package:frontend/services/edit_issues.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

/// The edits that need the person, for as long as their sheet is open.
class EditIssuesViewModel extends ViewModel<EditIssuesState>
    implements EditIssuesCommands {
  bool _isOpen = true;

  /// The merge that was picked from the list.
  int? _reviewed;
  final _sending = <int>{};

  @override
  EditIssuesState build() {
    final read = ref.watch(editIssuesProvider);
    final issues = read.value ?? const [];
    final asked = _askedOf(issues);
    return EditIssuesState(
      isOpen: _isOpen,
      status: _statusOf(read),
      issues: issues,
      asked: asked,
      merge: asked is MergeQuestion ? _mergeOf(asked) : null,
      sending: _sending,
      sendOffReason: _sendOffReason(),
    );
  }

  EditQuestion? _askedOf(List<EditIssue> issues) {
    if (issues case [final EditQuestion only]) return only;
    return issues.whereType<MergeQuestion>().firstWhereOrNull(
      (question) => question.entryId == _reviewed,
    );
  }

  QueuedMerge _mergeOf(MergeQuestion question) =>
      switch (ref.watch(queuedMergeProvider(question))) {
        AsyncValue(isLoading: true) => const MergeLoading(),
        AsyncValue(hasError: true) => const MergeUnread(),
        AsyncValue(:final value?) => MergeRead(value),
        _ => const MergeNotNeeded(),
      };

  static LoadStatus _statusOf(
    AsyncValue<List<EditIssue>> read,
  ) => switch (read) {
    AsyncValue(value: []) => const EmptyStatus(message: nothingToReviewMessage),
    AsyncValue(hasValue: true) => const ReadyStatus(),
    AsyncValue(isLoading: true) => const LoadingStatus(),
    _ => const ErrorStatus(message: editIssuesFailedMessage, canRetry: true),
  };

  String? _sendOffReason() {
    if (ref.watch(offlineModeProvider)) return unavailableOfflineMessage;
    return ref.watch(streamsUnavailableNowProvider)
        ? unavailableUntilServerAnswersMessage
        : null;
  }

  /// Whether the edit [id] is listed as an [I].
  bool _lists<I extends EditIssue>(int id) =>
      state.issues.any((issue) => issue is I && issue.entryId == id);

  @override
  void pressKeepMine(int id) {
    if (_lists<EditConflict>(id)) {
      unawaited(_answer((outbox) => outbox.resolveKeepMine(id)));
    }
  }

  @override
  void pressTakeServer(int id) {
    if (_lists<EditConflict>(id)) {
      unawaited(_answer((outbox) => outbox.resolveTakeServer(id)));
    }
  }

  @override
  void pressReview(int id) {
    if (!_lists<MergeQuestion>(id)) return;
    _reviewed = id;
    ref.invalidateSelf();
  }

  @override
  void pressMerge() {
    if (state case EditIssuesState(
      asked: MergeQuestion(:final entryId),
      merge: MergeRead() || MergeNotNeeded(),
    )) {
      unawaited(_answer((outbox) => outbox.resolveKeepMine(entryId)));
    }
  }

  @override
  void pressReadMergeAgain() {
    if (state case EditIssuesState(
      :final MergeQuestion asked,
      merge: MergeUnread(),
    )) {
      ref.invalidate(queuedMergeProvider(asked));
    }
  }

  @override
  void pressDiscardRename() {
    if (state.asked case MergeQuestion(:final entryId)) {
      unawaited(_answer((outbox) => outbox.resolveTakeServer(entryId)));
    }
  }

  @override
  void pressDecideLater() {
    if (state.asked == null || state.issues.length == 1) return close();
    _reviewed = null;
    ref.invalidateSelf();
  }

  @override
  void pressDismiss(int id) {
    if (_lists<RejectedEdit>(id)) {
      unawaited(_answer((outbox) => outbox.dismissRejected(id)));
    }
  }

  @override
  void pressTryAgain(int id) {
    if (state.sendOffReason != null || !_lists<UnsavedEdit>(id)) return;
    if (_sending.add(id)) unawaited(_sendAgain(id));
  }

  Future<void> _sendAgain(int id) async {
    ref.invalidateSelf();
    final outbox = ref.read(editOutboxProvider);
    await _tell(() async {
      if (await outbox.retry(id)) return;
      throw StateError('edit $id could not be sent');
    }, "Couldn't send the edit. Try again.");
    _sending.remove(id);
    if (ref.mounted) ref.invalidateSelf();
  }

  Future<void> _answer(Future<void> Function(EditOutbox outbox) give) => _tell(
    () => give(ref.read(editOutboxProvider)),
    "Couldn't save your answer. Try again.",
  );

  /// Says [failure] when [action] does not go through, also when the sheet is
  /// closed by then.
  Future<void> _tell(Future<void> Function() action, String failure) async {
    final effects = ref.read(effectsCommandsProvider);
    final message = await failureMessageOf(action, failure);
    if (message != null) effects.showToast(ToastMessage(message));
  }

  @override
  void retry() => ref.invalidate(editIssuesProvider);

  @override
  void close() {
    _isOpen = false;
    ref.invalidateSelf();
  }
}

final editIssuesStateProvider =
    NotifierProvider.autoDispose<EditIssuesViewModel, EditIssuesState>(
      EditIssuesViewModel.new,
    );

final editIssuesCommandsProvider = Provider.autoDispose<EditIssuesCommands>(
  (ref) => ref.watch(editIssuesStateProvider.notifier),
);
