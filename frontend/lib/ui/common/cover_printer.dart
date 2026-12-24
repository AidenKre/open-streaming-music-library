import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/ui/design/cover_print_job.dart';

/// Carries out [drawing] for [job].
typedef CoverPrintRunner =
    Future<Uint8List> Function(CoverDrawing drawing, CoverPrintJob job);

/// Runs the drawing of every printed cover, in an isolate in the background.
final coverPrintRunnerProvider = Provider<CoverPrintRunner>(
  (ref) => throw UnimplementedError(),
);

final coverPrinterProvider = Provider<CoverPrinter>(
  (ref) => CoverPrinter(ref.watch(coverPrintRunnerProvider)),
);

/// A cover whose picture is there but could not be printed.
class CoverNotPrinted implements Exception {
  const CoverNotPrinted(this.cause);

  final Object cause;

  @override
  String toString() => 'CoverNotPrinted: $cause';
}

/// Prints covers one after the other, and knows which of them are on the
/// screen. A cover is named by the [ImageProvider] that shows it.
class CoverPrinter {
  CoverPrinter(CoverPrintRunner run);

  /// Notes that one more widget shows [cover].
  void show(ImageProvider cover) => throw UnimplementedError();

  /// Notes that one widget less shows [cover]. After the last one, a cover that
  /// failed is forgotten, so that it is loaded anew when it is shown again.
  void leave(ImageProvider cover) => throw UnimplementedError();

  /// Prints [cover] in its turn, or gives null when nothing shows it by then.
  /// Throws a [CoverNotPrinted] when that fails.
  Future<ui.Image?> print(
    ImageProvider cover, {
    required CoverDrawing drawing,
    required PicturePixels picture,
    required CoverPrintSize size,
    required int seed,
  }) => throw UnimplementedError();

  void dispose() {}
}
