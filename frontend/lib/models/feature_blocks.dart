// Typed feature blocks of `/app/info`.
//
// Each block is independent: a malformed one is null (unsupported) and never
// affects another or throws. Unknown blocks and fields are ignored. `auth`
// and `server` stay out of here (the pre-session identity probe reads them).
import 'package:frontend/models/dto/json_fields.dart';

/// A positive integer `version` (a Dart `int`: 1.0, '1' and bools are not).
int? _version(Object? block) {
  if (block is! Map) return null;
  final v = block['version'];
  return v is int && v >= 1 ? v : null;
}

/// A limit kept only when it is an `int` >= 1 (the server never advertises
/// 0); otherwise unknown (null).
int? _limit(Map<Object?, Object?> limits, String key) {
  final v = jsonCountOrNull(limits, key);
  return v != null && v >= 1 ? v : null;
}

/// `history: {version}`: history sync.
class HistoryFeature {
  const HistoryFeature({required this.version});
  final int version;

  static HistoryFeature? fromJson(Object? block) {
    final v = _version(block);
    return v == null ? null : HistoryFeature(version: v);
  }
}

/// A size limit the server may or may not advertise. "No limit" and
/// "unknown" are different answers: the first is a fact, the second is not
/// knowing.
sealed class SizeLimit {
  const SizeLimit();

  /// The key present with null is no limit; an int of at least 1 is that
  /// many bytes; an absent key or anything else is unknown. Never read
  /// through the lenient count reader: there null means unknown.
  static SizeLimit read(Map<Object?, Object?> json, String key) {
    if (!json.containsKey(key)) return const SizeLimitUnknown();
    final value = json[key];
    if (value == null) return const SizeLimitNone();
    if (value is int && value >= 1) return SizeLimitBytes(value);
    return const SizeLimitUnknown();
  }
}

/// A limit of [bytes] (at least 1).
final class SizeLimitBytes extends SizeLimit {
  const SizeLimitBytes(this.bytes);
  final int bytes;
}

/// The server states there is no limit.
final class SizeLimitNone extends SizeLimit {
  const SizeLimitNone();
}

/// The server's answer did not say.
final class SizeLimitUnknown extends SizeLimit {
  const SizeLimitUnknown();
}

/// The effective upload limits the server advertises. Each count is null
/// when unknown (missing or malformed): never 0, never unlimited.
class UploadLimits {
  const UploadLimits({
    this.maxFilesPerBatch,
    this.maxFileBytes = const SizeLimitUnknown(),
    this.maxBatchBytes,
    this.receivesPerDevice,
  });

  factory UploadLimits.fromJson(Map<Object?, Object?> limits) => UploadLimits(
    maxFilesPerBatch: _limit(limits, 'max_files_per_batch'),
    maxFileBytes: SizeLimit.read(limits, 'max_file_bytes'),
    maxBatchBytes: _limit(limits, 'max_batch_bytes'),
    receivesPerDevice: _limit(limits, 'receives_per_device'),
  );

  // Unknown (null) for every count below: no client-side pre-check; the
  // server's answer decides. Exception: `receivesPerDevice`.

  final int? maxFilesPerBatch;
  final SizeLimit maxFileBytes;
  final int? maxBatchBytes;

  /// Unknown: one transfer at a time (the conservative bound), never 0 and
  /// never unlimited.
  final int? receivesPerDevice;
}

/// `uploads: {version, limits, audio_extensions}`.
class UploadsFeature {
  const UploadsFeature({
    required this.version,
    this.limits = const UploadLimits(),
    this.audioExtensions,
  });
  final int version;
  final UploadLimits limits;

  /// The file extensions the server takes as audio (lower case, no leading
  /// dot); null when the block did not list them, and then no folder is read.
  final List<String>? audioExtensions;

  /// [limits] for an upload of a folder; null while no folder can be read.
  UploadLimits? get folderLimits => audioExtensions == null ? null : limits;

  static UploadsFeature? fromJson(Object? block) {
    final v = _version(block);
    final limits = block is Map ? block['limits'] : null;
    if (v == null || limits is! Map) return null;
    final listed = (block as Map)['audio_extensions'];
    return UploadsFeature(
      version: v,
      limits: UploadLimits.fromJson(limits),
      audioExtensions: listed is List && listed.every((e) => e is String)
          ? List<String>.unmodifiable(listed.cast<String>())
          : null,
    );
  }
}

/// `library_tools: {version, server_delete, duplicate_review}`.
class LibraryToolsFeature {
  const LibraryToolsFeature({
    required this.version,
    required this.serverDelete,
    required this.duplicateReview,
  });
  final int version;
  final bool serverDelete;
  final bool duplicateReview;

  static LibraryToolsFeature? fromJson(Object? block) {
    final v = _version(block);
    if (v == null || block is! Map) return null;
    final serverDelete = block['server_delete'];
    final duplicateReview = block['duplicate_review'];
    if (serverDelete is! bool || duplicateReview is! bool) return null;
    return LibraryToolsFeature(
      version: v,
      serverDelete: serverDelete,
      duplicateReview: duplicateReview,
    );
  }
}

/// `lastfm: {available}` inside `integrations`.
class LastfmIntegration {
  const LastfmIntegration({required this.available});
  final bool available;

  static LastfmIntegration? fromJson(Object? block) {
    if (block is! Map) return null;
    final available = block['available'];
    return available is bool ? LastfmIntegration(available: available) : null;
  }
}

/// `integrations: {version, lastfm: {available}}`.
class IntegrationsFeature {
  const IntegrationsFeature({required this.version, this.lastfm});
  final int version;
  final LastfmIntegration? lastfm;

  static IntegrationsFeature? fromJson(Object? block) {
    final v = _version(block);
    if (v == null || block is! Map) return null;
    return IntegrationsFeature(
      version: v,
      lastfm: LastfmIntegration.fromJson(block['lastfm']),
    );
  }
}

/// Every feature block this client knows; null = unsupported.
class FeatureBlocks {
  const FeatureBlocks({
    this.history,
    this.uploads,
    this.libraryTools,
    this.integrations,
  });

  factory FeatureBlocks.fromJson(Map<String, dynamic> root) => FeatureBlocks(
    history: HistoryFeature.fromJson(root['history']),
    uploads: UploadsFeature.fromJson(root['uploads']),
    libraryTools: LibraryToolsFeature.fromJson(root['library_tools']),
    integrations: IntegrationsFeature.fromJson(root['integrations']),
  );

  final HistoryFeature? history;
  final UploadsFeature? uploads;
  final LibraryToolsFeature? libraryTools;
  final IntegrationsFeature? integrations;
}
