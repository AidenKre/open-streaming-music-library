import 'package:frontend/features/get_info/viewmodel/get_info_reading.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_state.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/quality_presets.dart';

/// The state of the Get info page from what the model says ([reading]) and what
/// the page holds itself. [justSaved] is an edit that is stored already and may
/// not be in [reading] yet. [editedFrom] is the track as it was when editing
/// began; null while not editing.
GetInfoState buildGetInfoState(
  GetInfoReading reading, {
  required MetadataEdit justSaved,
  required MetadataEdit edit,
  required TrackUI? editedFrom,
  required TagSuggestions? suggestions,
  required bool isSaving,
  required bool writesFile,
}) {
  final GetInfoReading(:track, :tags) = reading;
  final isEditing = editedFrom != null;
  final saved = withYearAndDate(justSaved.toPayload());
  Object? valueOf(String key) =>
      saved.containsKey(key) ? saved[key] : track.editableValue(key);
  return GetInfoState(
    status: reading.status,
    tabName: reading.tabName,
    title: trackTitleOrUnknown(valueOf('title') as String?),
    facts: _factsOf(track),
    tags: tags,
    stored: {for (final tag in tags) tag.key: valueOf(tag.key)},
    edit: edit,
    suggestions: isEditing ? suggestions : null,
    isEditing: isEditing,
    isSaving: isSaving,
    hasUnsavedChanges: isEditing && changesIn(edit, editedFrom).isNotEmpty,
    writesFile: writesFile,
    offersEdit: tags.isNotEmpty,
    offersConvert: reading.offersConvert,
  );
}

/// [edit] without the values that [track] has already.
MetadataEdit changesIn(MetadataEdit edit, TrackUI track) => edit.touched.fold(
  edit,
  (changes, key) => (edit.values[key] ?? '') == (track.editableValue(key) ?? '')
      ? changes.clearTouched(key)
      : changes,
);

GetInfoFacts _factsOf(TrackUI track) => GetInfoFacts(
  codec: AudioCodecFamily.labelOf(track.codec),
  bitrateKbps: track.bitrateKbps?.round(),
  sampleRateHz: track.sampleRateHz,
  bitDepth: track.bitDepth,
  length: durationOfSeconds(track.duration),
  channels: track.channels,
  serverBytes: track.masterSizeBytes,
  isOnDevice: track.isDownloaded,
  deviceBytes: track.fileSizeBytes,
  deviceQuality: qualityLabelOrNull(track.downloadedQuality),
  path: track.localPathLabel,
);
