import 'dart:math' as math;

import 'package:frontend/features/uploads/viewmodel/upload_storage_state.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/dto/upload_dtos.dart' show UploadUsage;
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/uploads/upload_storage_use.dart';

/// The storage-limit card for [usage]; null when it has no line.
UploadStorageState? uploadStorageOf(UploadUsage? usage) {
  if (usage == null) return null;
  final library = usage.usedText;
  final batch = _batchText(usage);
  final roomLeft = switch (usage.roomLeftBytes) {
    final bytes? => formatBytes(bytes),
    null => null,
  };
  if ((library ?? batch ?? roomLeft) == null) return null;
  return UploadStorageState(
    libraryText: library,
    usedFraction: library == null ? null : _usedFraction(usage),
    batchText: batch,
    roomLeftText: roomLeft,
  );
}

String? _batchText(UploadUsage usage) {
  final queued = usage.queuedBytes ?? 0;
  final hasLine = queued > 0 && usage.limit is! SizeLimitNone;
  return hasLine ? formatBytes(queued) : null;
}

double? _usedFraction(UploadUsage usage) =>
    switch ((usage.usedBytes, usage.limit)) {
      (final used?, SizeLimitBytes(:final bytes)) => math.min(1, used / bytes),
      _ => null,
    };
