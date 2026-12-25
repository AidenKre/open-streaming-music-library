import 'dart:math' as math;

import 'package:frontend/features/uploads/viewmodel/upload_storage_state.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/dto/upload_dtos.dart' show UploadUsage;
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/uploads/upload_storage_use.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

/// The storage-limit card of the Uploads page; null while it has no line.
final uploadStorageProvider = Provider.autoDispose<UploadStorageState?>((ref) {
  final usage = ref.watch(uploadUsageProvider);
  if (usage == null) return null;
  final card = UploadStorageState(
    libraryText: usage.usedText,
    usedFraction: _usedFraction(usage),
    batchText: switch (usage) {
      UploadUsage(limit: SizeLimitNone()) => null,
      UploadUsage(:final queuedBytes?) when queuedBytes > 0 => formatBytes(
        queuedBytes,
      ),
      _ => null,
    },
    roomLeftText: switch (usage.roomLeftBytes) {
      final bytes? => formatBytes(bytes),
      null => null,
    },
  );
  final hasLine =
      (card.libraryText ?? card.batchText ?? card.roomLeftText) != null;
  return hasLine ? card : null;
});

double? _usedFraction(UploadUsage usage) => switch ((
  usage.usedText,
  usage.usedBytes,
  usage.limit,
)) {
  (_?, final used?, SizeLimitBytes(:final bytes)) => math.min(1, used / bytes),
  _ => null,
};
