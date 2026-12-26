import 'dart:async';

import 'package:frontend/features/get_info/viewmodel/get_info_collection_state.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_commands.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_prompts.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_state.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/field_suggester.dart';

/// What a Get info page holds itself, beside what the model says.
typedef TagEditing = ({
  bool isEditing,
  MetadataEdit edit,

  /// The last edit that was stored, until the library tells of it.
  MetadataEdit justSaved,

  /// Null until the user has set the switch.
  bool? writesFile,
  bool isSaving,
  TagSuggestions? suggestions,
});

/// Sends an edit that is stored on this device, and gives what the user is told
/// of that; null for nothing.
typedef SendEdit = Future<String?> Function();

/// The editing of the tags on a Get info page. It lives as long as the page is
/// open on some tab.
abstract class GetInfoEditor<S extends GetInfoEditState> extends ViewModel<S>
    implements GetInfoCommands {
  bool _isEditing = false;
  MetadataEdit _edit = const MetadataEdit.empty();
  MetadataEdit _justSaved = const MetadataEdit.empty();
  bool? _writesFile;
  bool _isSaving = false;
  TagSuggestions? _suggestions;

  /// What the page was opened for, as it was then.
  LibraryScope get opened;

  /// What Convert is for.
  LibraryScope get convertScope;

  /// The state from what the model said last and what the page holds itself.
  S stateWith(TagEditing editing);

  /// Editing starts: remembers the version that an edit builds on.
  void rememberVersion();

  /// Why the open edit cannot go on, as the user is told it; null while it can.
  ToastMessage? get whyEditEnds => null;

  /// Puts [changes] in the edit outbox, once each question about them has its
  /// yes. Null when they are not there. The page can close before this has
  /// ended.
  Future<SendEdit?> store(MetadataEdit changes, EditWriteMode mode);

  /// What a subclass gives as its state when it is built. [isNews]: the library
  /// has told of the track, album or artist since the last time.
  S buildEditing({required bool isNews}) {
    keepWhileOpen(ref, OpenGetInfo(opened));
    _suggestions = ref.watch(fieldSuggesterProvider(opened));
    if (isNews) _justSaved = const MetadataEdit.empty();
    return _currentState();
  }

  S _currentState() {
    final state = _stateNow();
    if (!_isEditing) return state;
    // A save that runs keeps what it started with.
    final why = _isSaving ? null : whyEditEnds;
    if (why == null && state.offersEdit) return state;
    _dropEdit();
    if (why != null) {
      // Not at once: this can run while the state is being built.
      final effects = ref.read(effectsCommandsProvider);
      scheduleMicrotask(() => effects.showToast(why));
    }
    return _stateNow();
  }

  S _stateNow() => stateWith((
    isEditing: _isEditing,
    edit: _edit,
    justSaved: _justSaved,
    writesFile: _writesFile,
    isSaving: _isSaving,
    suggestions: _isEditing ? _suggestions : null,
  ));

  void _show() => state = _currentState();

  void _dropEdit() {
    _isEditing = false;
    _edit = const MetadataEdit.empty();
    _writesFile = null;
  }

  bool get _canChange => state.isEditing && !_isSaving;

  FieldSuggester get _suggester =>
      ref.read(fieldSuggesterProvider(opened).notifier);

  @override
  void pressEdit() {
    if (!state.offersEdit || state.isEditing) return;
    rememberVersion();
    _isEditing = true;
    // On for a write that waits, it stays on when that is done meanwhile.
    if (state.writesFile) _writesFile = true;
    _show();
  }

  @override
  void pressCancel() {
    if (!_canChange) return;
    _suggester.stop();
    _dropEdit();
    _show();
  }

  @override
  void changeTag(String key, Object? value) {
    if (!_canChange) return;
    // Emptied, a tag that differs among the tracks is each track's own again.
    final isOwnAgain = value == null && !state.stored.containsKey(key);
    _edit = isOwnAgain ? _edit.clearTouched(key) : _edit.set(key, value);
    _suggester.typed(key, value?.toString() ?? '');
    _show();
  }

  @override
  void setWritesFile({required bool writesFile}) {
    if (!_canChange) return;
    _writesFile = writesFile;
    _show();
  }

  @override
  void pressSave() {
    if (!_canChange) return;
    _suggester.stop();
    unawaited(_save());
  }

  Future<void> _save() async {
    final effects = ref.read(effectsCommandsProvider);
    final log = ref.read(failureLogProvider);
    final changes = _edit.changesFrom(state.stored).submitted;
    final mode = state.writesFile
        ? EditWriteMode.dbAndMaster
        : EditWriteMode.dbOnly;
    _setSaving(true);
    final SendEdit? send;
    try {
      send = await store(changes, mode);
      if (send != null) {
        _dropEdit();
        _justSaved = changes;
      }
    } catch (error, stack) {
      log(
        'An edit could not be stored',
        name: 'GetInfoEditor',
        error: error,
        stackTrace: stack,
      );
      effects.showToast(const ToastMessage("Couldn't save the changes."));
      return;
    } finally {
      _setSaving(false);
    }
    final message = await send?.call();
    if (message != null) effects.showToast(ToastMessage(message));
  }

  void _setSaving(bool isSaving) {
    _isSaving = isSaving;
    if (ref.mounted) _show();
  }

  @override
  void pressConvert() {
    if (!state.offersConvert) return;
    ref.read(effectsCommandsProvider).open(OpenConvert(convertScope));
  }

  @override
  bool pressBack() {
    if (_isSaving) return true;
    if (!state.hasUnsavedChanges) return false;
    ref
        .read(promptCommandsProvider)
        .publish(discardChangesPrompt(onConfirm: _discardAndLeave));
    return true;
  }

  void _discardAndLeave() {
    if (!ref.mounted) return;
    pressCancel();
    final navigation = ref.read(navigationProvider);
    final page = navigation.openPagesOf(navigation.tab).lastOrNull;
    if (page?.destination == OpenGetInfo(opened)) {
      ref.read(navigationCommandsProvider).close(page!);
    }
  }
}

/// Said of a save that has nothing to send.
const noChangesToast = ToastMessage('No changes to save');

/// What the user is told of a stored edit; null where the edit needs an answer.
String? standingMessage(EditStanding standing) => switch (standing) {
  .saved => 'Saved',
  .saving => serverIsSavingText,
  .waiting => 'Saved — will sync when online',
  .held => 'Saved on this device. Not on the server yet.',
  .unresolved => null,
};
