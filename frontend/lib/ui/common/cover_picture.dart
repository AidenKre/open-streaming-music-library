import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/cover_size.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/ui/design/cover_print_job.dart';

import 'cover_printer.dart';
import 'printed_cover.dart';

/// Loads a cover through the cache and fills its box with it; what sticks out
/// of the box is cut off. It loads the thumbnail that fits the width it is
/// drawn at in physical pixels, or the original where none is wide enough, and
/// decodes it at most [maxDecodedCoverPixels] wide and high.
///
/// Until the picture is there it shows [loading], also after a change of
/// [coverArtId] or of the size. Without an id, and after a load that failed, it
/// shows [missing]. A load that failed is tried again when the connection
/// returns; others are not.
///
/// With a [print] it shows the print of the picture in the same way, on
/// [coverPaper] unless a [ShownPrintScope] holds it. Where only the printing
/// failed it shows the picture itself.
class CoverPicture extends ConsumerStatefulWidget {
  const CoverPicture(
    this.coverArtId, {
    super.key,
    this.print,
    this.width,
    this.height,
    required this.loading,
    this.frame,
    required this.missing,
  });

  /// Null for something without a cover.
  final int? coverArtId;

  /// How the picture is printed; null for the picture itself.
  final CoverPrint? print;

  /// The size of the picture; null for as much as there is room.
  final double? width;
  final double? height;

  final Widget loading;

  /// Puts something around the picture, such as a cut to another shape. Not
  /// around [loading] or [missing].
  final Widget Function(Widget picture)? frame;

  final Widget missing;

  @override
  ConsumerState<CoverPicture> createState() => _CoverPictureState();
}

/// A cover, the size it is decoded or printed at, and the style of a print.
typedef _WantedPicture = ({
  int coverArtId,
  int? width,
  int? height,
  CoverStyle? style,
});

class _CoverPictureState extends ConsumerState<CoverPicture> {
  /// Gives a new load of the same cover a key of its own.
  int _retry = 0;

  /// What failed and how often the connection had returned by then, null when
  /// what is shown now did not fail. Without a number only the printing failed,
  /// which a connection does not mend.
  ({_WantedPicture picture, int? reconnects})? _failed;

  /// Names the [Image]. One that failed shows its failure until it gets a
  /// picture, whichever it is to load, so another has to take its place.
  Key _imageKey = UniqueKey();

  /// The print that is shown or loading, null without one.
  PrintedCover? _print;

  /// What the holder of the cover is told about [_print], null without one.
  ShownPrint? _forHolder;

  @override
  void dispose() {
    _showPrint(null);
    super.dispose();
  }

  /// Tells the printer and the holder which print is on the screen now.
  void _showPrint(PrintedCover? print) {
    final old = _print;
    if (print == old) return;
    print?.printer.show(print);
    old?.printer.leave(old);
    _print = print;
    _forHolder?.follow(print);
  }

  /// Leaves a failure behind when [wanted] is another picture, or when the
  /// connection has returned since.
  void _prepareLoad(_WantedPicture wanted, {required int reconnects}) {
    final failed = _failed;
    if (failed == null) return;
    if (failed.picture == wanted) {
      if (failed.reconnects == null || failed.reconnects == reconnects) return;
      _retry = reconnects;
    }
    _failed = null;
    _imageKey = UniqueKey();
  }

  @override
  Widget build(BuildContext context) {
    _forHolder = ShownPrintScope.maybeOf(context);
    final coverArtId = widget.coverArtId;
    if (coverArtId == null) {
      _showPrint(null);
      return widget.missing;
    }

    final reconnects = ref.watch(coverArtReconnectsProvider);
    final covers = ref.watch(coverArtCacheProvider);
    final printer = ref.watch(coverPrinterProvider);
    final pixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;

    return LayoutBuilder(
      builder: (_, room) {
        final width = widget.width ?? _finite(room.maxWidth);
        final height = widget.height ?? _finite(room.maxHeight);
        final print = widget.print;
        if (print == null) {
          final wanted = (
            coverArtId: coverArtId,
            width: _decodedPixels(width, pixelRatio),
            height: _decodedPixels(height, pixelRatio),
            style: null,
          );
          _prepareLoad(wanted, reconnects: reconnects);
          _showPrint(null);
          return _image(_pictureFrom(covers, wanted), wanted, width, height);
        }

        final size = coverPrintSizeFor(
          max(width ?? 0, height ?? 0),
          pixelRatio: pixelRatio,
        );
        final wanted = (
          coverArtId: coverArtId,
          width: size.width,
          height: size.width,
          style: print.style,
        );
        _prepareLoad(wanted, reconnects: reconnects);
        final printed = PrintedCover(
          covers: covers,
          printer: printer,
          coverArtId: coverArtId,
          print: print,
          size: size,
          retry: _retry,
        );
        _showPrint(printed);
        return _image(printed, wanted, width, height);
      },
    );
  }

  ImageProvider _pictureFrom(
    CoverArtCacheManager covers,
    _WantedPicture wanted,
  ) => covers.imageProvider(
    wanted.coverArtId,
    cacheWidth: wanted.width,
    cacheHeight: wanted.height,
    retry: _retry,
    size: CoverSize.forWidth(wanted.width),
  );

  Widget _image(
    ImageProvider image,
    _WantedPicture wanted,
    double? width,
    double? height,
  ) => Image(
    key: _imageKey,
    image: image,
    width: width,
    height: height,
    fit: BoxFit.cover,
    // Neither builder calls setState: they run during a build.
    frameBuilder: (_, picture, frame, wasThereAtOnce) {
      if (!wasThereAtOnce && frame == null) return widget.loading;
      _failed = null;
      final shown = widget.print == null || _forHolder != null
          ? picture
          : ColoredBox(color: coverPaper, child: picture);
      return widget.frame?.call(shown) ?? shown;
    },
    errorBuilder: (_, error, _) {
      final hasPicture = error is CoverNotPrinted;
      _failed = (
        picture: wanted,
        reconnects: hasPicture ? null : ref.read(coverArtReconnectsProvider),
      );
      return hasPicture ? _plainPicture() : widget.missing;
    },
  );

  Widget _plainPicture() => CoverPicture(
    widget.coverArtId,
    width: widget.width,
    height: widget.height,
    loading: widget.loading,
    frame: widget.frame,
    missing: widget.missing,
  );
}

double? _finite(double length) => length.isFinite && length > 0 ? length : null;

int? _decodedPixels(double? length, double pixelRatio) => length == null
    ? null
    : (length * pixelRatio).ceil().clamp(1, maxDecodedCoverPixels);
