import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/ui/design/character_masks.dart';
import 'package:frontend/ui/design/cover_print.dart';
import 'package:frontend/ui/design/cover_print_job.dart';
import 'package:frontend/ui/design/tokens.dart';

/// Carries out [drawing] for [job].
typedef CoverPrintRunner =
    Future<Uint8List> Function(CoverDrawing drawing, CoverPrintJob job);

/// Runs the drawing of every printed cover, in an isolate in the background.
final coverPrintRunnerProvider = Provider<CoverPrintRunner>(
  (ref) =>
      (drawing, job) => compute(drawing, job, debugLabel: 'cover print'),
);

final coverPrinterProvider = Provider<CoverPrinter>((ref) {
  final printer = CoverPrinter(ref.watch(coverPrintRunnerProvider));
  ref.onDispose(printer.dispose);
  return printer;
});

/// A cover whose picture is there but could not be printed.
class CoverNotPrinted implements Exception {
  const CoverNotPrinted(this.cause);

  final Object cause;

  @override
  String toString() => 'CoverNotPrinted: $cause';
}

/// Prints covers one after the other, those in sight first. A cover is named by
/// the [ImageProvider] that shows it.
class CoverPrinter {
  CoverPrinter(this._run);

  final CoverPrintRunner _run;
  final _masks = KeptMasks(coverCharacters);

  /// How many widgets show each cover.
  final _shown = <ImageProvider, int>{};

  /// How many of those widgets are in sight, and not on a hidden tab or under
  /// another page.
  final _inSight = <ImageProvider, int>{};

  /// Those of the shown covers that could not be printed.
  final _failed = <ImageProvider>{};

  /// The prints that wait for their turn, in the order they were asked for.
  final _waiting = <({ImageProvider cover, Completer<void> turn})>[];
  bool _isPrinting = false;

  /// Notes that one more widget shows [cover].
  void show(ImageProvider cover) => _shown.addOne(cover);

  /// Notes that one widget less shows [cover].
  void leave(ImageProvider cover) {
    _shown.takeOne(cover);
    if (!isShown(cover) && _failed.remove(cover)) forget(cover);
  }

  /// Notes that [cover] could not be printed. It is loaded anew when it is
  /// shown again after every widget that shows it now has left.
  void giveUp(ImageProvider cover) =>
      isShown(cover) ? _failed.add(cover) : forget(cover);

  /// Has [cover] loaded anew wherever it is shown next.
  void forget(ImageProvider cover) =>
      PaintingBinding.instance.imageCache.evict(cover);

  /// Notes that one more of the widgets that show [cover] is in sight.
  void comeIntoSight(ImageProvider cover) => _inSight.addOne(cover);

  /// Notes that one of them less is in sight.
  void goOutOfSight(ImageProvider cover) => _inSight.takeOne(cover);

  bool isShown(ImageProvider cover) => _shown.containsKey(cover);

  /// Prints [cover] in its turn, or gives null when nothing shows it by then.
  /// Throws a [CoverNotPrinted] when that fails.
  Future<ui.Image?> print(
    ImageProvider cover, {
    required CoverDrawing drawing,
    required PicturePixels picture,
    required CoverPrintSize size,
    required int seed,
  }) async {
    final turn = Completer<void>();
    _waiting.add((cover: cover, turn: turn));
    _callNext();
    await turn.future;
    try {
      final masks = await _masks.of(size.characterSize);
      if (!isShown(cover)) return null;
      // In the light theme too: a cover looks the same in both.
      const theme = OsmlTokens.dark;
      final job = CoverPrintJob(
        picture: picture,
        size: size,
        masks: masks,
        inks: (
          text: theme.color(.text),
          first: theme.color(.firstInk),
          second: theme.color(.secondInk),
        ),
        seed: seed,
      );
      return await _imageOf(await _run(drawing, job), size.width);
    } catch (error) {
      throw CoverNotPrinted(error);
    } finally {
      _isPrinting = false;
      _callNext();
    }
  }

  void _callNext() {
    if (_isPrinting || _waiting.isEmpty) return;
    _isPrinting = true;
    final inSight = _waiting.indexWhere(
      (print) => _inSight.containsKey(print.cover),
    );
    _waiting.removeAt(max(inSight, 0)).turn.complete();
  }

  void dispose() => _masks.dispose();
}

/// Counts widgets by the cover they show.
extension on Map<ImageProvider, int> {
  void addOne(ImageProvider cover) =>
      update(cover, (widgets) => widgets + 1, ifAbsent: () => 1);

  void takeOne(ImageProvider cover) {
    final left = this[cover]! - 1;
    left > 0 ? this[cover] = left : remove(cover);
  }
}

Future<ui.Image> _imageOf(Uint8List pixels, int width) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
  final descriptor = ui.ImageDescriptor.raw(
    buffer,
    width: width,
    height: width,
    pixelFormat: .rgba8888,
  );
  final codec = await descriptor.instantiateCodec();
  final frame = await codec.getNextFrame();
  codec.dispose();
  descriptor.dispose();
  buffer.dispose();
  return frame.image;
}
