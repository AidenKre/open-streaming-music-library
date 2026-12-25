import 'dart:async';

import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:riverpod/riverpod.dart';

/// What the library suggests for the tag that is being typed in; null while
/// there is nothing. The library is asked once the typing has paused, and an
/// answer for a text that has changed since is dropped.
class FieldSuggester extends Notifier<TagSuggestions?> {
  FieldSuggester(this.subject);

  static const _pause = Duration(milliseconds: 250);

  /// What the tags are of: each form has its own suggestions.
  final Object subject;

  Timer? _question;

  /// Rises with every change, so that an answer can tell whether it is late.
  int _changes = 0;

  @override
  TagSuggestions? build() {
    ref.onDispose(() => _question?.cancel());
    return null;
  }

  /// The user changed the tag [key], which now reads [text].
  void typed(String key, String text) {
    final canSuggest =
        suggestedEditableFields.contains(key) && text.trim().isNotEmpty;
    if (!canSuggest) return stop();
    _dropQuestion();
    if (state?.key != key) state = null;
    _question = Timer(_pause, () => unawaited(_ask(key, text)));
  }

  /// Takes the suggestions away, and drops an answer that is still to come.
  void stop() {
    _dropQuestion();
    state = null;
  }

  void _dropQuestion() {
    _question?.cancel();
    _changes++;
  }

  Future<void> _ask(String key, String text) async {
    final asked = _changes;
    var texts = const <String>[];
    try {
      texts = await ref.read(editOutboxProvider).fieldSuggestions(key, text);
    } catch (error, stack) {
      if (!ref.mounted) return;
      ref.read(failureLogProvider)(
        'Suggestions could not be read',
        name: 'FieldSuggester',
        error: error,
        stackTrace: stack,
      );
    }
    if (!ref.mounted || asked != _changes) return;
    state = texts.isEmpty ? null : (key: key, texts: List.unmodifiable(texts));
  }
}

final fieldSuggesterProvider = NotifierProvider.autoDispose
    .family<FieldSuggester, TagSuggestions?, Object>(FieldSuggester.new);
