import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/cover_print_job.dart';

/// Stands in for the isolate that prints covers: a print waits until the test
/// ends it.
class HeldPrints {
  /// Every print that was begun, in order.
  final jobs = <CoverPrintJob>[];
  final drawings = <CoverDrawing>[];

  final _open = <Completer<Uint8List>>[];

  List<int> get seeds => [for (final job in jobs) job.seed];

  Future<Uint8List> run(CoverDrawing drawing, CoverPrintJob job) {
    expect(_open, isEmpty, reason: 'one print at a time');
    drawings.add(drawing);
    jobs.add(job);
    final print = Completer<Uint8List>();
    _open.add(print);
    return print.future;
  }

  /// Ends the open print with one that is all [color], clear where that is.
  void finish(Color color) {
    final Color(:a, :r, :g, :b) = color;
    final width = jobs.last.size.width;
    _open.removeLast().complete(
      Uint8List.fromList([
        for (var pixel = 0; pixel < width * width; pixel++)
          for (final part in [a * r, a * g, a * b, a]) (part * 255).round(),
      ]),
    );
  }

  /// Ends the open print with an error.
  void fail() => _open.removeLast().completeError(StateError('no print'));
}

/// Prints at once, on the isolate of the test.
Future<Uint8List> printHere(CoverDrawing drawing, CoverPrintJob job) async =>
    drawing(job);
