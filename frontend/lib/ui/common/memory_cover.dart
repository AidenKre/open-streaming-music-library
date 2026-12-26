import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/ui/design/cover_print_job.dart';

import 'cover.dart';
import 'cover_printer.dart';
import 'printed_cover.dart';

/// A picture that is held in memory, such as the one inside a file, drawn in
/// the style of the covers. It fills the box it is given. Without a picture,
/// while its print is made and where it is no picture, a [CoverPlaceholder]
/// stands there. Where only the printing fails, the picture itself does.
class MemoryCover extends ConsumerStatefulWidget {
  const MemoryCover(this.bytes, {super.key});

  /// An image file; null without one.
  final Uint8List? bytes;

  @override
  ConsumerState<MemoryCover> createState() => _MemoryCoverState();
}

class _MemoryCoverState extends ConsumerState<MemoryCover> {
  /// Kept while the picture, the style and the size stay: the image cache knows
  /// a print by its instance.
  _MemoryPrint? _print;

  /// Whether the page of the cover is in sight.
  bool _isInSight = false;

  /// Tells what holds the cover which print it shows; null where nothing holds
  /// it.
  ShownPrint? _holder;

  @override
  void dispose() {
    _show(null);
    super.dispose();
  }

  /// Tells the printer and the holder which print is on the screen now.
  void _show(_MemoryPrint? print) {
    final old = _print;
    if (print == old) return;
    print?.printer.show(print);
    old?.printer.leave(old);
    if (_isInSight) {
      print?.printer.comeIntoSight(print);
      old?.printer.goOutOfSight(old);
    }
    _print = print;
    _holder?.follow(null);
  }

  /// Tells the printer whether the print is in sight.
  void _tellInSight(bool isInSight) {
    if (isInSight == _isInSight) return;
    _isInSight = isInSight;
    final print = _print;
    if (print == null) return;
    isInSight
        ? print.printer.comeIntoSight(print)
        : print.printer.goOutOfSight(print);
  }

  @override
  Widget build(BuildContext context) {
    _holder = ShownPrintScope.maybeOf(context);
    _tellInSight(TickerMode.valuesOf(context).enabled);
    final bytes = widget.bytes;
    final style = ref.watch(coverStyleProvider);
    final printer = ref.watch(coverPrinterProvider);
    const missing = CoverPlaceholder();
    if (bytes == null || style == null) {
      _show(null);
      return missing;
    }
    final pixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    final print = coverPrintFor(style);
    return LayoutBuilder(
      builder: (_, room) {
        final width = room.maxWidth;
        if (width <= 0) return missing;
        if (print == null) {
          _show(null);
          return _plain(bytes, coverPixelsFor(width, pixelRatio: pixelRatio));
        }
        final size = coverPrintSizeFor(width, pixelRatio: pixelRatio);
        if (_print?.isOf(bytes, print, size) != true) {
          _show(_MemoryPrint(bytes, print, size, printer));
        }
        return _printed(_print!);
      },
    );
  }

  Widget _plain(Uint8List bytes, int pixels) => _image(
    CoveringImage(MemoryImage(bytes), width: pixels, height: pixels),
    onError: (_) => const CoverPlaceholder(),
  );

  Widget _printed(_MemoryPrint print) => _image(
    print,
    onShown: () => _holder?.follow(print),
    onError: (error) {
      _holder?.follow(null);
      return error is CoverNotPrinted
          ? _plain(print.bytes, print.size.pictureWidth)
          : const CoverPlaceholder();
    },
  );

  /// [image], with the placeholder until it is there.
  Widget _image(
    ImageProvider image, {
    VoidCallback? onShown,
    required Widget Function(Object error) onError,
  }) => Image(
    image: image,
    width: double.infinity,
    height: double.infinity,
    fit: BoxFit.cover,
    frameBuilder: (_, picture, frame, wasThereAtOnce) {
      if (!wasThereAtOnce && frame == null) {
        return const CoverPlaceholder();
      }
      onShown?.call();
      return picture;
    },
    errorBuilder: (_, error, _) => onError(error),
  );
}

/// The print of the picture in [bytes]. Each is an image of its own.
class _MemoryPrint extends ImageProvider<_MemoryPrint> {
  _MemoryPrint(this.bytes, this.print, this.size, this.printer);

  final Uint8List bytes;
  final CoverPrint print;
  final CoverPrintSize size;
  final CoverPrinter printer;

  bool isOf(Uint8List bytes, CoverPrint print, CoverPrintSize size) =>
      identical(bytes, this.bytes) && print == this.print && size == this.size;

  @override
  Future<_MemoryPrint> obtainKey(ImageConfiguration configuration) =>
      Future.value(this);

  @override
  ImageStreamCompleter loadImage(
    _MemoryPrint key,
    ImageDecoderCallback decode,
  ) => printStream(
    this,
    printer,
    () async => printer.print(
      this,
      drawing: print.drawing,
      picture: await pixelsOf(
        CoveringImage(
          MemoryImage(bytes),
          width: size.pictureWidth,
          height: size.pictureWidth,
        ),
      ),
      size: size,
      // Two files do not have the same flaws.
      seed: bytes.length,
    ),
  );
}
