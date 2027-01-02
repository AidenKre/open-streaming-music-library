import 'package:frontend/features/get_info/viewmodel/get_info_editor.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_reading.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_state.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/collection_info.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/quality_presets.dart';

/// The state of the Get info page from what the model says ([reading]) and what
/// the page holds itself. An edit that is stored already may not be in
/// [reading] yet.
GetInfoState buildGetInfoState(GetInfoReading reading, TagEditing editing) {
  final GetInfoReading(:track, :tags) = reading;
  final TagEditing(:justSaved, :edit) = editing;
  final saved = withYearAndDate(justSaved.toPayload());
  Object? valueOf(String key) =>
      saved.containsKey(key) ? saved[key] : track.editableValue(key);
  final stored = {for (final tag in tags) tag.key: valueOf(tag.key)};
  return GetInfoState(
    status: reading.status,
    tabName: reading.tabName,
    title: trackTitleOrUnknown(valueOf('title') as String?),
    isSingle: !namesAlbum(track.album),
    facts: _factsOf(track),
    trackTotal: _totalFor(
      valueOf('track_number') as int?,
      _tracksOnDisc(reading.album, valueOf('disc_number') as int?),
    ),
    discTotal: _totalFor(
      valueOf('disc_number') as int?,
      reading.album?.facts.discCount,
    ),
    tags: tags,
    stored: stored,
    edit: edit,
    suggestions: editing.suggestions,
    isEditing: editing.isEditing,
    isSaving: editing.isSaving,
    hasUnsavedChanges: edit.changesFrom(stored).isNotEmpty,
    writesFile: editing.writesFile ?? reading.isFileWriteQueued,
    offersEdit: tags.isNotEmpty,
    offersConvert: reading.offersConvert,
  );
}

/// Numbers begin again on each disc.
int? _tracksOnDisc(AlbumInfo? album, int? discNumber) {
  final disc = TrackUI.discOf(discNumber);
  return album?.editedTracks
      .where((track) => TrackUI.discOf(track.discNumber) == disc)
      .length;
}

/// [total] where [number] can be one of so many.
int? _totalFor(int? number, int? total) =>
    number != null && total != null && number >= 1 && number <= total
    ? total
    : null;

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
