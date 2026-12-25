import 'dart:async';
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

/// Prints covers one after the other, and knows which of them are on the
/// screen. A cover is named by the [ImageProvider] that shows it.
class CoverPrinter {
  CoverPrinter(this._run);

  final CoverPrintRunner _run;
  final _masks = KeptMasks(coverCharacters);

  /// How many widgets show each cover.
  final _shown = <ImageProvider, int>{};

  /// Those of them that failed.
  final _failed = <ImageProvider>{};

  /// The end of the last print that was asked for.
  Future<void> _last = Future.value();

  /// Notes that one more widget shows [cover].
  void show(ImageProvider cover) =>
      _shown.update(cover, (widgets) => widgets + 1, ifAbsent: () => 1);

  /// Notes that one widget less shows [cover].
  void leave(ImageProvider cover) {
    final widgets = _shown[cover]! - 1;
    if (widgets > 0) {
      _shown[cover] = widgets;
      return;
    }
    _shown.remove(cover);
    if (_failed.remove(cover)) _forget(cover);
  }

  /// Notes that the load of [cover] came to nothing. It is loaded anew when it
  /// is shown again after every widget that shows it now has left.
  void giveUp(ImageProvider cover) =>
      isShown(cover) ? _failed.add(cover) : _forget(cover);

  void _forget(ImageProvider cover) =>
      PaintingBinding.instance.imageCache.evict(cover);

  /// Notes that one more of the widgets that show [cover] is in sight.
  void comeIntoSight(ImageProvider cover) => throw UnimplementedError();

  /// Notes that one of them less is in sight.
  void goOutOfSight(ImageProvider cover) => throw UnimplementedError();

  bool isShown(ImageProvider cover) => _shown.containsKey(cover);

  /// Prints [cover] in its turn, or gives null when nothing shows it by then.
  /// Throws a [CoverNotPrinted] when that fails.
  Future<ui.Image?> print(
    ImageProvider cover, {
    required CoverDrawing drawing,
    required PicturePixels picture,
    required CoverPrintSize size,
    required int seed,
  }) {
    Future<ui.Image?> inTurn() async {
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
      }
    }

    final print = _last.then((_) => inTurn());
    _last = print.then<void>((_) {}, onError: (_) {});
    return print;
  }

  void dispose() => _masks.dispose();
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
