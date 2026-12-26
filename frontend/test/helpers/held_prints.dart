import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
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

/// The prints that [printHere] has made in this test file, by all they were
/// made from but the bytes of the picture and of the masks.
final _made = <Object, List<(CoverPrintJob, Uint8List)>>{};

/// Prints at once, on the isolate of the test. A print that was made before,
/// from all the same, is given again.
Future<Uint8List> printHere(CoverDrawing drawing, CoverPrintJob job) async {
  final CoverPrintJob(:picture, :size, :masks, :inks, :seed) = job;
  final alike = _made.putIfAbsent((
    drawing,
    size,
    inks,
    seed,
    picture.width,
    picture.height,
    masks.width,
    masks.height,
  ), () => []);
  for (final (made, print) in alike) {
    if (listEquals(made.picture.rgba, picture.rgba) &&
        listEquals(made.masks.ink, masks.ink)) {
      return print;
    }
  }
  final print = drawing(job);
  alike.add((job, print));
  return print;
}
