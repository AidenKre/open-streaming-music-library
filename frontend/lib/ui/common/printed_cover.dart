import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/ui/design/cover_print_job.dart';

/// How covers are printed: the [drawing], and the [style] it draws, which the
/// prints are stored under.
typedef CoverPrint = ({CoverStyle style, CoverDrawing drawing});

class PrintedCover extends ImageProvider<PrintedCover> {
  const PrintedCover();

  @override
  Future<PrintedCover> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);
}
