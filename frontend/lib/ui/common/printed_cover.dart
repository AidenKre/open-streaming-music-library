import 'dart:async';
import 'dart:developer' as developer;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/models/cover_size.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/ui/design/cover_print_job.dart';

import 'cover_printer.dart';

/// How covers are printed: the [drawing], and the [style] it draws, which the
/// prints are stored under.
typedef CoverPrint = ({CoverStyle style, CoverDrawing drawing});

/// The print of a cover: the stored one, or a new one, which is then stored.
///
/// A widget tells the [printer] while it shows this, and whether it is in
/// sight. One that nothing shows any more when its turn comes, or when it
/// fails, is not kept, so that it is loaded anew when it is shown again.
///
/// It fails with a [CoverNotPrinted] when only the printing failed. That
/// failure stays for as long as a widget shows this. One of the picture is not
/// kept: what shows this next asks for the picture again.
class PrintedCover extends ImageProvider<PrintedCover> {
  PrintedCover({
    required this.covers,
    required this.printer,
    required this.coverArtId,
    required this.print,
    required this.size,
    this.retry = 0,
  }) : _key = covers.drawnCoverKey(coverArtId, style: print.style, size: size);

  final CoverArtCacheManager covers;
  final CoverPrinter printer;
  final int coverArtId;
  final CoverPrint print;
  final CoverPrintSize size;

  /// Another value is another image: a load that failed is tried again.
  final int retry;

  /// What the print is stored under.
  final String _key;

  @override
  Future<PrintedCover> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    PrintedCover key,
    ImageDecoderCallback decode,
  ) {
    final clearsBefore = covers.clears;
    return printStream(
      this,
      printer,
      () async => await _stored(decode) ?? await _printed(clearsBefore),
    );
  }

  /// Null when there is none, or none that can be read.
  Future<ui.Image?> _stored(ImageDecoderCallback decode) async {
    try {
      final file = await covers.drawnCover(_key);
      if (file == null) return null;
      final codec = await decode(await ui.ImmutableBuffer.fromUint8List(file));
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    } catch (error) {
      _log('stored print not read', error);
      return null;
    }
  }

  /// Null when nothing showed the cover when its turn came.
  Future<ui.Image?> _printed(int clearsBefore) async {
    // No larger than the print needs it.
    final picture = covers.imageProvider(
      coverArtId,
      cacheWidth: size.pictureWidth,
      cacheHeight: size.pictureWidth,
      retry: retry,
      size: CoverSize.forWidth(size.pictureWidth),
    );
    final image = await printer.print(
      this,
      drawing: print.drawing,
      picture: await pixelsOf(picture),
      size: size,
      seed: coverArtId,
    );
    if (image != null) unawaited(_store(image.clone(), clearsBefore));
    return image;
  }

  Future<void> _store(ui.Image image, int clearsBefore) async {
    try {
      final file = await image.toByteData(format: ui.ImageByteFormat.png);
      await covers.storeDrawnCover(
        _key,
        file!.buffer.asUint8List(),
        clearsBefore: clearsBefore,
      );
    } catch (error) {
      _log('print not stored', error);
    } finally {
      image.dispose();
    }
  }

  void _log(String what, Object error) =>
      developer.log('$what: ${error.runtimeType}', name: 'PrintedCover');

  @override
  bool operator ==(Object other) =>
      other is PrintedCover && other._key == _key && other.retry == retry;

  @override
  int get hashCode => Object.hash(_key, retry);

  @override
  String toString() => 'PrintedCover($_key, retry: $retry)';
}

/// The print that a cover shows, for what holds the cover on the page and draws
/// the print once more. Null while the cover shows none: without a picture,
/// while its first print loads, or in a style that is not printed.
class ShownPrint extends ChangeNotifier implements ValueListenable<ui.Image?> {
  ImageProvider? _followed;
  ImageStream? _stream;
  ImageInfo? _shown;

  late final _listener = ImageStreamListener(
    (image, _) => _take(image),
    // The cover itself shows what has become of it.
    onError: (_, _) => _take(null),
  );

  @override
  ui.Image? get value => _shown?.image;

  /// Takes the image of [print], or none for null. Only for a print that is
  /// loaded: any other would be loaded by this at once, also during a fast
  /// scroll, when an [Image] waits.
  void follow(ImageProvider? print) {
    if (print == _followed) return;
    _stream?.removeListener(_listener);
    _followed = print;
    _stream = print?.resolve(ImageConfiguration.empty)?..addListener(_listener);
    if (print == null && _shown != null) _take(null);
  }

  void _take(ImageInfo? image) {
    final old = _shown;
    _shown = image;
    notifyListeners();
    old?.dispose();
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _shown?.dispose();
    super.dispose();
  }
}

/// Tells the cover in [child] that something holds it, which lays the paper
/// under its print. The cover makes [shown] follow the print it shows.
class ShownPrintScope extends InheritedWidget {
  const ShownPrintScope({super.key, required this.shown, required super.child});

  final ShownPrint shown;

  static ShownPrint? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShownPrintScope>()?.shown;

  @override
  bool updateShouldNotify(ShownPrintScope old) => shown != old.shown;
}

/// The image stream of a print of [cover], which [load] makes: null when
/// nothing showed the cover when its turn came.
ImageStreamCompleter printStream(
  ImageProvider cover,
  CoverPrinter printer,
  Future<ui.Image?> Function() load,
) {
  final loaded = _shownPrint(cover, printer, load);
  final stream = OneFrameImageStreamCompleter(loaded);
  // Its end finds the stream there even when nothing listens any more and the
  // pictures in memory were dropped; an error would be reported.
  final handle = stream.keepAlive();
  unawaited(
    loaded.then((_) => handle.dispose(), onError: (_) => handle.dispose()),
  );
  return stream;
}

Future<ImageInfo> _shownPrint(
  ImageProvider cover,
  CoverPrinter printer,
  Future<ui.Image?> Function() load,
) async {
  try {
    final image = await load();
    if (image != null) return ImageInfo(image: image);
    printer.forget(cover);
  } catch (error) {
    error is CoverNotPrinted ? printer.giveUp(cover) : printer.forget(cover);
    if (printer.isShown(cover)) rethrow;
  }
  // Nothing waits for it any more, and an error would be reported.
  return Completer<ImageInfo>().future;
}

/// The pixels of [picture], for the printer.
Future<PicturePixels> pixelsOf(ImageProvider picture) async {
  final loaded = Completer<ImageInfo>();
  final stream = picture.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (picture, _) {
      stream.removeListener(listener);
      loaded.complete(picture);
    },
    onError: (error, stack) {
      stream.removeListener(listener);
      loaded.completeError(error, stack);
    },
  );
  stream.addListener(listener);
  final info = await loaded.future;
  try {
    final bytes = await info.image.toByteData();
    if (bytes == null) {
      throw const CoverNotPrinted('the picture is not readable');
    }
    return (
      rgba: bytes.buffer.asUint8List(),
      width: info.image.width,
      height: info.image.height,
    );
  } finally {
    info.dispose();
  }
}
