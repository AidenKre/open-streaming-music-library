import 'package:frontend/features/get_info/viewmodel/build_get_info_state.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_commands.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_editor.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_prompts.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_reading.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_state.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:riverpod/riverpod.dart';

/// The Get info page of one track.
class GetInfoViewModel extends GetInfoEditor<GetInfoState> {
  GetInfoViewModel(this.opened);

  @override
  final TrackScope opened;

  GetInfoReading? _lastReading;

  /// The revision and the tags of the track when Edit was pressed.
  int? _editedRevision;
  Map<String, Object?>? _editedTags;

  GetInfoReading get _reading => _lastReading!;

  @override
  TrackScope get convertScope => TrackScope(_reading.track);

  @override
  GetInfoState build() {
    final reading = ref.watch(getInfoReadingProvider(opened));
    final isNews = !identical(reading.track, _lastReading?.track);
    _lastReading = reading;
    return buildEditing(isNews: isNews);
  }

  @override
  GetInfoState stateWith(TagEditing editing) =>
      buildGetInfoState(_reading, editing);

  @override
  void rememberVersion() {
    _editedRevision = _reading.track.revision;
    _editedTags = _reading.track.editableTags;
  }

  @override
  Future<SendEdit?> store(MetadataEdit changes, EditWriteMode mode) async {
    final uuid = opened.track.uuidId;
    final revision = _editedRevision;
    final outbox = ref.read(editOutboxProvider);
    final library = ref.read(browseRepositoryProvider);
    final effects = ref.read(effectsCommandsProvider);
    final prompts = ref.read(promptCommandsProvider);
    switch (await outbox.planSave(uuid, changes, mode)) {
      case EditSavePlan.noChanges:
        effects.showToast(noChangesToast);
        return null;
      case EditSavePlan.confirmMasterWrite:
        if (!await askAboutFileWrite(prompts, files: 1)) return null;
      case EditSavePlan.ready:
        break;
    }
    // A sync can have removed it since the page was drawn.
    if (await library.getTrack(uuid) == null) return null;
    final entryId = await outbox.enqueue(
      uuidId: uuid,
      edit: changes,
      writeMode: mode,
      baseRevision: revision,
      seenTags: _editedTags,
    );
    return () async => standingMessage(await outbox.sendTrackEdit(entryId!));
  }
}

final getInfoStateProvider = NotifierProvider.autoDispose
    .family<GetInfoViewModel, GetInfoState, TrackScope>(GetInfoViewModel.new);

final getInfoCommandsProvider = Provider.autoDispose
    .family<GetInfoCommands, TrackScope>(
      (ref, opened) => ref.watch(getInfoStateProvider(opened).notifier),
    );
