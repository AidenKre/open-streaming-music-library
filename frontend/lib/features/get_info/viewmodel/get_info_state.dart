import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/metadata_edit.dart';

/// What is said while the server saves an edit in the background.
const serverIsSavingText = 'The server is saving the changes.';

/// What a Get info page shows of anything it can be opened for: its tags, and
/// how they are being edited.
abstract class GetInfoEditState extends ValueEqual {
  GetInfoEditState({
    required this.status,
    required this.tabName,
    required List<FieldDescriptor> tags,
    required Map<String, Object?> stored,
    required this.edit,
    required this.suggestions,
    required this.isEditing,
    required this.isSaving,
    required this.hasUnsavedChanges,
    required this.writesFile,
    required this.offersEdit,
    required this.offersConvert,
  }) : tags = List.unmodifiable(tags),
       stored = Map.unmodifiable(stored);

  /// Loading until the library is read and it is known what can be edited. An
  /// [EmptyStatus] with a message when the library does not have the track,
  /// album or artist any more.
  final LoadStatus status;

  /// The name of the tab that is shown.
  final String tabName;

  /// The tags the server lets a user edit, in its order. Empty when there are
  /// none: the page is view-only then.
  final List<FieldDescriptor> tags;

  /// The value of each of [tags] without the [edit], by its key; null for one
  /// that is not known.
  final Map<String, Object?> stored;

  /// What was typed since Edit was pressed; empty while not [isEditing].
  final MetadataEdit edit;

  /// For the tag that is being typed in; null while there are none.
  final TagSuggestions? suggestions;

  final bool isEditing;

  /// Whether a save is under way: it is not stored on this device yet, or waits
  /// for the answer to its question.
  final bool isSaving;

  /// Whether [edit] differs from [stored].
  final bool hasUnsavedChanges;

  /// Whether a save rewrites the files on the server too.
  final bool writesFile;

  final bool offersEdit;
  final bool offersConvert;

  @override
  List<Object?> get fields => [
    status,
    tabName,
    tags,
    stored,
    edit,
    suggestions,
    isEditing,
    isSaving,
    hasUnsavedChanges,
    writesFile,
    offersEdit,
    offersConvert,
  ];
}

/// The Get info page of one track.
final class GetInfoState extends GetInfoEditState {
  GetInfoState({
    required super.status,
    required super.tabName,
    required this.title,
    required this.isSingle,
    required this.facts,
    required this.trackTotal,
    required this.discTotal,
    required super.tags,
    required super.stored,
    required super.edit,
    required super.suggestions,
    required super.isEditing,
    required super.isSaving,
    required super.hasUnsavedChanges,
    required super.writesFile,
    required super.offersEdit,
    required super.offersConvert,
  });

  /// As a person reads it: a track without a title has its stand-in here.
  final String title;

  /// Whether the track is on no album, so that it has no track or disc number.
  final bool isSingle;

  final GetInfoFacts facts;

  /// How many tracks the disc of the track has, and how many discs its album
  /// has. Each is null where it or the track's number for it is not known, and
  /// where that number cannot be one of so many.
  final int? trackTotal;
  final int? discTotal;

  @override
  List<Object?> get fields => [
    ...super.fields,
    title,
    isSingle,
    facts,
    trackTotal,
    discTotal,
  ];
}

/// What is known of the audio and the files of a track, and cannot be edited.
/// What is not known is null.
final class GetInfoFacts extends ValueEqual {
  const GetInfoFacts({
    required this.codec,
    required this.bitrateKbps,
    required this.sampleRateHz,
    required this.bitDepth,
    required this.length,
    required this.channels,
    required this.serverBytes,
    required this.isOnDevice,
    required this.deviceBytes,
    required this.deviceQuality,
    required this.path,
    this.isDownloadDamaged = false,
  });

  /// As a person reads it: 'FLAC'.
  final String? codec;
  final int? bitrateKbps;
  final int? sampleRateHz;

  /// Null too for a lossy file, which has none.
  final int? bitDepth;
  final Duration? length;
  final int? channels;

  /// The size of the file on the server.
  final int? serverBytes;

  /// Whether the track is downloaded, and plays from this device.
  final bool isOnDevice;

  /// Whether there is a download that does not play.
  final bool isDownloadDamaged;

  /// The size of the download. Null too when there is none.
  final int? deviceBytes;

  /// The quality of the download, as a person reads it ('Original',
  /// '320 kbps'). Null too when there is none.
  final String? deviceQuality;

  /// Where the file of the download is. Null when there is none.
  final String? path;

  @override
  List<Object?> get fields => [
    codec,
    bitrateKbps,
    sampleRateHz,
    bitDepth,
    length,
    channels,
    serverBytes,
    isOnDevice,
    isDownloadDamaged,
    deviceBytes,
    deviceQuality,
    path,
  ];
}
