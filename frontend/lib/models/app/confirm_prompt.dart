import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:riverpod/riverpod.dart';

/// What a confirm deletes, for a question that lists it: [lead] above the
/// [rows], and below them the [note] of what stays.
typedef Deletions = ({String lead, List<String> rows, String note});

/// A yes-or-no question, as view model state.
@immutable
final class ConfirmPrompt {
  const ConfirmPrompt({
    required this.title,
    required this.body,
    this.deletes,
    this.warning,
    required this.confirmLabel,
    this.destructive = false,
    required this.onConfirm,
    required this.onCancel,
  });

  final String title;
  final String body;

  /// The list of what the confirm deletes. [body] then stands between its rows
  /// and its note, and is empty where there is nothing more to say; null for
  /// none.
  final Deletions? deletes;

  /// The sentence that must not be missed, such as that the answer cannot be
  /// undone. It stands out below [body] and stays in sight while a long [body]
  /// scrolls; null for none.
  final String? warning;
  final String confirmLabel;
  final bool destructive;
  final void Function() onConfirm;
  final void Function() onCancel;
}

/// Every published prompt is answered exactly once: by [confirm], by [cancel],
/// or as a cancel when another prompt replaces it.
abstract interface class PromptCommands {
  /// Makes [prompt] the active one. Publishing the active prompt again does
  /// nothing.
  void publish(ConfirmPrompt prompt);

  /// Closes [prompt], then calls its confirm. Does nothing unless it is the
  /// active one.
  void confirm(ConfirmPrompt prompt);

  /// Closes [prompt], then calls its cancel. Does nothing unless it is the
  /// active one.
  void cancel(ConfirmPrompt prompt);
}

/// Takes the answer to a question: whether the user confirmed it.
typedef PromptAnswer = void Function(bool isConfirmed);

/// Publishes the prompt that [promptFor] builds and gives its answer, false
/// also when another prompt replaces it.
Future<bool> askPrompt(
  PromptCommands prompts,
  ConfirmPrompt Function(PromptAnswer onAnswer) promptFor,
) {
  final answer = Completer<bool>();
  prompts.publish(promptFor(answer.complete));
  return answer.future;
}

class ActivePrompt extends Notifier<ConfirmPrompt?> implements PromptCommands {
  @override
  ConfirmPrompt? build() => null;

  @override
  void publish(ConfirmPrompt prompt) {
    final replaced = state;
    if (identical(replaced, prompt)) return;
    state = prompt;
    replaced?.onCancel();
  }

  @override
  void confirm(ConfirmPrompt prompt) {
    if (!_isActive(prompt)) return;
    state = null;
    prompt.onConfirm();
  }

  @override
  void cancel(ConfirmPrompt prompt) {
    if (!_isActive(prompt)) return;
    state = null;
    prompt.onCancel();
  }

  bool _isActive(ConfirmPrompt prompt) => identical(state, prompt);
}

final activePromptProvider = NotifierProvider<ActivePrompt, ConfirmPrompt?>(
  ActivePrompt.new,
);

final promptCommandsProvider = Provider<PromptCommands>(
  (ref) => ref.watch(activePromptProvider.notifier),
);
