import 'package:frontend/models/dto/json_fields.dart';
import 'package:frontend/models/dto/track_metadata_dto.dart';

class ClientTrackDto {
  final String uuidId;
  final TrackMetadataDto metadata;
  final int createdAt;
  final int lastUpdated;

  /// Monotonic per-track revision, sourced from the track payload (not the
  /// `ChangeEntryDto` envelope, which is the sync watermark). The server
  /// always sends a concrete int; it becomes the conflict-detection base for
  /// edits (Option A).
  final int revision;

  /// Size in bytes and bit depth of the track's file on the server; null =
  /// unknown, never 0. A lossy file has no bit depth.
  final int? masterSizeBytes;
  final int? bitDepth;

  /// Counts the files the track has had on the server; null = unknown.
  final int? fileVersion;

  const ClientTrackDto({
    required this.uuidId,
    required this.metadata,
    required this.createdAt,
    required this.lastUpdated,
    required this.revision,
    required this.masterSizeBytes,
    required this.bitDepth,
    required this.fileVersion,
  });

  /// Typed reads: a malformed field is a [FormatException], and so is a missing
  /// one, except what is said of the file, which is then unknown.
  factory ClientTrackDto.fromJson(Map<String, dynamic> json) {
    return ClientTrackDto(
      uuidId: jsonString(json, 'uuid_id'),
      metadata: TrackMetadataDto.fromJson(
        jsonObject(json['metadata'], 'metadata'),
      ),
      createdAt: jsonWholeInt(json, 'created_at'),
      lastUpdated: jsonWholeInt(json, 'last_updated'),
      revision: jsonWholeInt(json, 'revision'),
      masterSizeBytes: jsonWholeIntOrNull(json, 'master_size'),
      bitDepth: jsonWholeIntOrNull(json, 'bits_per_sample'),
      fileVersion: jsonWholeIntOrNull(json, 'file_version'),
    );
  }
}
