import 'dart:async';

import 'package:frontend/features/get_info/viewmodel/build_get_info_state.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_commands.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_prompts.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_reading.dart';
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
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/field_suggester.dart';
import 'package:riverpod/riverpod.dart';

/// The Get info page of one track. It lives as long as the page is open on some
/// tab.
class GetInfoViewModel extends ViewModel<GetInfoState>
    implements GetInfoCommands {
  GetInfoViewModel(this.opened);

  /// The track as it was when the page was opened.
  final TrackScope opened;

  GetInfoReading? _lastReading;
  TagSuggestions? _suggestions;

  /// The track as it was when Edit was pressed; null while not editing.
  TrackUI? _editedFrom;
  MetadataEdit _edit = const MetadataEdit.empty();

  /// The last edit that was stored, until the library tells of the track again.
  MetadataEdit _justSaved = const MetadataEdit.empty();

  /// Null until the user has set the switch.
  bool? _writesFile;
  bool _isSaving = false;

  GetInfoReading get _reading => _lastReading!;

  @override
  GetInfoState build() {
    keepWhileOpen(ref, OpenGetInfo(opened));
    final reading = ref.watch(getInfoReadingProvider(opened));
    _suggestions = ref.watch(fieldSuggesterProvider(opened));
    if (!identical(reading.track, _lastReading?.track)) {
      _justSaved = const MetadataEdit.empty();
    }
    _lastReading = reading;
    return _currentState();
  }

  GetInfoState _currentState() {
    if (_reading.tags.isEmpty) _dropEdit();
    return buildGetInfoState(
      _reading,
      justSaved: _justSaved,
      edit: _edit,
      isEditing: _editedFrom != null,
      suggestions: _suggestions,
      isSaving: _isSaving,
      writesFile: _writesFile ?? _reading.isFileWriteQueued,
    );
  }

  void _show() => state = _currentState();

  void _dropEdit() {
    _editedFrom = null;
    _edit = const MetadataEdit.empty();
    _writesFile = null;
  }

  bool get _canChange => state.isEditing && !_isSaving;

  FieldSuggester get _suggester =>
      ref.read(fieldSuggesterProvider(opened).notifier);

  @override
  void pressEdit() {
    if (!state.offersEdit || state.isEditing) return;
    _editedFrom = _reading.track;
    // The switch stays on when that write is done meanwhile.
    if (_reading.isFileWriteQueued) _writesFile = true;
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
    _edit = _edit.set(key, value);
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

  /// The page can close before this has ended.
  Future<void> _save() async {
    final outbox = ref.read(editOutboxProvider);
    final effects = ref.read(effectsCommandsProvider);
    final log = ref.read(failureLogProvider);
    final uuid = opened.track.uuidId;
    _setSaving(true);
    final bool isStored;
    try {
      isStored = await _store(outbox, uuid);
    } catch (error, stack) {
      log(
        'An edit could not be stored',
        name: 'GetInfoViewModel',
        error: error,
        stackTrace: stack,
      );
      effects.showToast(const ToastMessage("Couldn't save the changes."));
      return;
    } finally {
      _setSaving(false);
    }
    if (!isStored) return;
    final message = switch (await outbox.sendTrackEdit(uuid)) {
      TrackEditStanding.saved => 'Saved',
      TrackEditStanding.waiting => 'Saved — will sync when online',
      TrackEditStanding.held => 'Saved on this device. Not on the server yet.',
      TrackEditStanding.unresolved => null,
    };
    if (message != null) effects.showToast(ToastMessage(message));
  }

  void _setSaving(bool isSaving) {
    _isSaving = isSaving;
    if (ref.mounted) _show();
  }

  /// Puts the changes in the [outbox], once a question about them has its yes.
  /// Answers whether they are there.
  Future<bool> _store(EditOutbox outbox, String uuid) async {
    final before = _editedFrom!;
    final changes = _edit.changesFrom(state.stored).submitted;
    final mode = state.writesFile
        ? EditWriteMode.dbAndMaster
        : EditWriteMode.dbOnly;
    final library = ref.read(browseRepositoryProvider);
    final effects = ref.read(effectsCommandsProvider);
    final prompts = ref.read(promptCommandsProvider);
    switch (await outbox.planSave(uuid, changes, mode)) {
      case EditSavePlan.noChanges:
        effects.showToast(const ToastMessage('No changes to save'));
        return false;
      case EditSavePlan.confirmMasterWrite:
        if (!await _confirmsFileWrite(prompts)) return false;
      case EditSavePlan.ready:
        break;
    }
    // A sync can have removed it since the page was drawn.
    if (await library.getTrack(uuid) == null) return false;
    await outbox.enqueue(
      uuidId: uuid,
      edit: changes,
      writeMode: mode,
      baseRevision: before.revision,
    );
    _dropEdit();
    _justSaved = changes;
    return true;
  }

  Future<bool> _confirmsFileWrite(PromptCommands prompts) {
    final answer = Completer<bool>();
    prompts.publish(
      fileWritePrompt(
        onConfirm: () => answer.complete(true),
        onCancel: () => answer.complete(false),
      ),
    );
    return answer.future;
  }

  @override
  void pressConvert() {
    if (!state.offersConvert) return;
    ref
        .read(effectsCommandsProvider)
        .open(OpenConvert(TrackScope(_reading.track)));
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

final getInfoStateProvider = NotifierProvider.autoDispose
    .family<GetInfoViewModel, GetInfoState, TrackScope>(GetInfoViewModel.new);

final getInfoCommandsProvider = Provider.autoDispose
    .family<GetInfoCommands, TrackScope>(
      (ref, opened) => ref.watch(getInfoStateProvider(opened).notifier),
    );
