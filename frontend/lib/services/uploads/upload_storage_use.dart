import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/dto/upload_dtos.dart' show UploadUsage;
import 'package:frontend/models/feature_blocks.dart';

/// What the library takes of the storage limit. Each is null while a figure it
/// is made of is unknown.
extension UploadStorageUse on UploadUsage {
  /// What the library holds and what waits on the server.
  int? get usedBytes => switch ((libraryBytes, waitingBytes)) {
    (final library?, final waiting?) => library + waiting,
    _ => null,
  };

  /// "At least 40.00 GB of 50.00 GB": [usedBytes] out of the limit, if there is
  /// one.
  String? get usedText {
    final (used, unknownSizes) = (usedBytes, librarySizesUnknown);
    if (used == null || unknownSizes == null) return null;
    final text = '${unknownSizes > 0 ? 'At least ' : ''}${formatBytes(used)}';
    return switch (limit) {
      SizeLimitBytes(:final bytes) => '$text of ${formatBytes(bytes)}',
      SizeLimitNone() => text,
      SizeLimitUnknown() => null,
    };
  }

  /// "At most 10.00 GB": the limit less [usedBytes]. Null also without a limit.
  String? get roomLeftText {
    final (used, unknownSizes) = (usedBytes, librarySizesUnknown);
    if (used == null || unknownSizes == null) return null;
    return switch (limit) {
      SizeLimitBytes(:final bytes) when used >= bytes => formatBytes(0),
      SizeLimitBytes(:final bytes) =>
        '${unknownSizes > 0 ? 'At most ' : ''}${formatBytes(bytes - used)}',
      _ => null,
    };
  }
}

/// The storage line: what the library and the uploads waiting on
/// the server take, against the limit. Null while a field it needs is
/// unknown, so an unknown size is never shown as zero. When the bytes queued
/// to upload are known and above 0, ", {size} queued to upload" follows;
/// an unknown or 0 figure adds nothing.
String? usageLineText(UploadUsage? usage) {
  final used = usage?.usedText;
  if (used == null) return null;
  final line = '$used used';
  final queued = usage!.queuedBytes;
  if (queued == null || queued <= 0) return line;
  return '$line, ${formatBytes(queued)} queued to upload';
}

/// How many files wait to be checked by the server; null at 0
/// and while the count is unknown.
String? waitingToCheckText(UploadUsage? usage) {
  final n = usage?.waitingToCheck;
  if (n == null || n <= 0) return null;
  return '${countText(n, '1 file', 'files')} waiting to be checked';
}

/// Said while the server holds its background work back and files wait to be
/// checked; null otherwise and while either is unknown.
String? serverBusyText(UploadUsage? usage) {
  final waiting = usage?.waitingToCheck;
  if (usage?.backgroundPaused != true || waiting == null || waiting <= 0) {
    return null;
  }
  return 'The server is busy. Checking is slower until it is quieter.';
}
