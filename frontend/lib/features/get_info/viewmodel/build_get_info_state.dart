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
/// not be in [reading] yet.
GetInfoState buildGetInfoState(
  GetInfoReading reading, {
  required MetadataEdit justSaved,
  required MetadataEdit edit,
  required bool isEditing,
  required TagSuggestions? suggestions,
  required bool isSaving,
  required bool writesFile,
}) {
  final GetInfoReading(:track, :tags) = reading;
  final saved = withYearAndDate(justSaved.toPayload());
  Object? valueOf(String key) =>
      saved.containsKey(key) ? saved[key] : track.editableValue(key);
  final stored = {for (final tag in tags) tag.key: valueOf(tag.key)};
  return GetInfoState(
    status: reading.status,
    tabName: reading.tabName,
    title: trackTitleOrUnknown(valueOf('title') as String?),
    facts: _factsOf(track),
    tags: tags,
    stored: stored,
    edit: edit,
    suggestions: isEditing ? suggestions : null,
    isEditing: isEditing,
    isSaving: isSaving,
    hasUnsavedChanges: isEditing && changesIn(edit, stored).isNotEmpty,
    writesFile: writesFile,
    offersEdit: tags.isNotEmpty,
    offersConvert: reading.offersConvert,
  );
}

/// [edit] without the values that are [stored] already.
MetadataEdit changesIn(MetadataEdit edit, Map<String, Object?> stored) =>
    edit.touched.fold(
      edit,
      (changes, key) => (edit.values[key] ?? '') == (stored[key] ?? '')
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
  isDownloadDamaged: track.isDownloadDamaged,
  deviceBytes: track.fileSizeBytes,
  deviceQuality: qualityLabelOrNull(track.downloadedQuality),
  path: track.localPathLabel,
);
