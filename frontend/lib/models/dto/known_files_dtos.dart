// The server's answer about files it already knows (`known-files`). A file
// absent from the answer is unknown.

import 'package:frontend/models/dto/json_fields.dart';

/// What the server holds for a digest and length it knows.
enum KnownFileStatus { inLibrary, waiting, failedBefore }

/// One file asked about: its digest and length (`KnownFileIn`).
class KnownFileQuery {
  const KnownFileQuery(this.sha256, this.byteLength);

  final String sha256;
  final int byteLength;

  Map<String, dynamic> toJson() => {
    'sha256': sha256,
    'byte_length': byteLength,
  };
}

/// One file the server knows (`KnownFileOut`).
class KnownFile {
  const KnownFile({
    required this.sha256,
    required this.byteLength,
    required this.status,
    this.trackUuid,
    this.itemUuid,
    this.state,
    this.errorCode,
  });

  /// The entry, or null when its status is one the app does not know.
  static KnownFile? fromJson(Map<String, dynamic> json) {
    final status = switch (jsonString(json, 'status')) {
      'in_library' => KnownFileStatus.inLibrary,
      'waiting' => KnownFileStatus.waiting,
      'failed_before' => KnownFileStatus.failedBefore,
      _ => null,
    };
    if (status == null) return null;
    return KnownFile(
      sha256: jsonString(json, 'sha256'),
      byteLength: jsonInt(json, 'byte_length'),
      status: status,
      trackUuid: jsonStringOrNull(json, 'track_uuid'),
      itemUuid: jsonStringOrNull(json, 'item_uuid'),
      state: jsonStringOrNull(json, 'state'),
      errorCode: jsonStringOrNull(json, 'error_code'),
    );
  }

  final String sha256;
  final int byteLength;
  final KnownFileStatus status;
  final String? trackUuid;
  final String? itemUuid;
  final String? state;
  final String? errorCode;
}

/// The answer of `POST /tracks/uploads/known-files` (`KnownFilesOut`): only
/// the files the server knows, entries with an unknown status left out.
class KnownFiles {
  const KnownFiles(this.known);

  factory KnownFiles.fromJson(Map<String, dynamic> json) {
    final known = <KnownFile>[];
    for (final entry in jsonList(json, 'known')) {
      final file = KnownFile.fromJson(jsonObject(entry, 'a known file'));
      if (file != null) known.add(file);
    }
    return KnownFiles(known);
  }

  final List<KnownFile> known;
}
