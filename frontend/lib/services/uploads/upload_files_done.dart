import 'dart:math' as math;

import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

/// How far an upload is.
extension UploadFilesDone on UploadRunSummary {
  /// The files that need nothing more to arrive: sent, or ended in another way.
  /// Null while the files found are unknown, and never more than those.
  int? get filesDone => switch (filesFound) {
    final found? => math.min(found, _handledOf(found) - unsent),
    null => null,
  };

  /// The [found] files dealt with, without those over the storage limit. More
  /// than [heldFiles] once rows that ended long ago are deleted.
  int _handledOf(int found) => math.max(heldFiles, switch (state) {
    UploadRunState.sending ||
    UploadRunState.done => (filesPrepared ?? 0) - (notSentLimit ?? 0),
    UploadRunState.stoppedAtLimit => found - (notSentLimit ?? found),
    _ => 0,
  });
}
