import 'dart:math' as math;

import 'package:frontend/services/download/download_queue.dart';

/// How much of a download has come, above 0 and at most 1. Null until some
/// has: a job starts at 0 before anything is known.
double? knownProgress(Active status) =>
    status.progress > 0 ? math.min(status.progress, 1) : null;
