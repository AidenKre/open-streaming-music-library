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
/// of the box is cut off. The longer side of the box, in physical pixels, says
/// whether it loads a thumbnail or the original, as [CoverSize.forWidth] has
/// it, and how large that is decoded: at most [maxDecodedCoverPixels]. There
/// are a few sizes for that, those of [coverPixelsFor], so that a box that
/// grows pixel by pixel does not load a picture for each.
///
/// Until the picture is there it shows [loading], also after a change of
/// [coverArtId] or of the style of the [print]. After a change of the size
/// alone the old picture stays until the new one is there. Without an id, and
/// after a load that failed, it shows [missing]. A load that failed is tried
/// again when the connection returns, at once if it did so while the picture
/// loaded, and when its page goes out of sight or comes back; others are not.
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

/// A cover, the width and height it is decoded or printed at, null for its own,
/// and the style of a print.
typedef _WantedPicture = ({int coverArtId, int? side, CoverStyle? style});

class _CoverPictureState extends ConsumerState<CoverPicture> {
  /// Gives a new load of the same cover a key of its own.
  int _retry = 0;

  /// What was loaded last and how often the connection had returned when that
  /// began.
  ({_WantedPicture picture, int reconnects})? _begun;

  /// What failed and how often the connection had returned when its load began,
  /// null when what is shown now did not fail. Without a number only the
  /// printing failed, which a connection does not mend.
  ({_WantedPicture picture, int? reconnects})? _failed;

  /// What the [Image] has on the screen, null before its first picture and
  /// after a failure.
  _WantedPicture? _shown;

  /// Names the [Image]. One that failed shows its failure until it gets a
  /// picture, whichever it is to load, so another has to take its place.
  Key _imageKey = UniqueKey();

  /// The print that is shown or loading, null without one.
  PrintedCover? _print;

  /// Whether the page of the cover is in sight.
  bool _isInSight = false;

  /// Tells what holds the cover which print it shows; null where nothing holds
  /// it.
  ShownPrint? _forHolder;

  @override
  void dispose() {
    _showPrint(null);
    super.dispose();
  }

  /// Tells the printer which print is on the screen now. The holder is only
  /// told when there is none: it takes a print once that is loaded.
  void _showPrint(PrintedCover? print) {
    final old = _print;
    if (print == old) return;
    print?.printer.show(print);
    old?.printer.leave(old);
    if (_isInSight) {
      print?.printer.comeIntoSight(print);
      old?.printer.goOutOfSight(old);
    }
    _print = print;
    if (print == null) _forHolder?.follow(null);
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

  /// Leaves a failure behind when [wanted] is another picture, or when the
  /// connection has returned since its load began.
  void _prepareLoad(_WantedPicture wanted, {required int reconnects}) {
    final failed = _failed;
    if (failed != null) {
      if (failed.picture == wanted) {
        if (failed.reconnects == null || failed.reconnects == reconnects) {
          return;
        }
        _retry = reconnects;
      }
      _failed = null;
      _begun = null;
      _imageKey = UniqueKey();
    }
    if (_begun?.picture != wanted) {
      _begun = (picture: wanted, reconnects: reconnects);
    }
  }

  @override
  Widget build(BuildContext context) {
    _forHolder = ShownPrintScope.maybeOf(context);
    // Here and not where the cover is laid out, which one under an opened page
    // is not.
    _tellInSight(TickerMode.valuesOf(context).enabled);
    final coverArtId = widget.coverArtId;
    if (coverArtId == null) {
      _showPrint(null);
      _shown = null;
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
        final longerSide = max(width ?? 0.0, height ?? 0.0);
        final print = widget.print;
        if (print == null) {
          final wanted = (
            coverArtId: coverArtId,
            side: longerSide == 0
                ? null
                : coverPixelsFor(longerSide, pixelRatio: pixelRatio),
            style: null,
          );
          _prepareLoad(wanted, reconnects: reconnects);
          _showPrint(null);
          return _image(
            _pictureFrom(covers, wanted),
            wanted,
            width,
            height,
            reconnects: reconnects,
          );
        }

        final size = coverPrintSizeFor(longerSide, pixelRatio: pixelRatio);
        final wanted = (
          coverArtId: coverArtId,
          side: size.width,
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
        return _image(printed, wanted, width, height, reconnects: reconnects);
      },
    );
  }

  ImageProvider _pictureFrom(
    CoverArtCacheManager covers,
    _WantedPicture wanted,
  ) => covers.imageProvider(
    wanted.coverArtId,
    cacheWidth: wanted.side,
    cacheHeight: wanted.side,
    retry: _retry,
    size: CoverSize.forWidth(wanted.side),
  );

  Widget _image(
    ImageProvider image,
    _WantedPicture wanted,
    double? width,
    double? height, {
    required int reconnects,
  }) => Image(
    key: _imageKey,
    image: image,
    width: width,
    height: height,
    fit: BoxFit.cover,
    gaplessPlayback: true,
    // Neither builder calls setState at once: they run during a build.
    frameBuilder: (_, picture, frame, wasThereAtOnce) {
      if (wasThereAtOnce || frame != null) {
        _failed = null;
        _shown = wanted;
        _forHolder?.follow(_print);
      } else if ((_shown?.coverArtId, _shown?.style) !=
          (wanted.coverArtId, wanted.style)) {
        _forHolder?.follow(null);
        return widget.loading;
      }
      final shown = widget.print == null || _forHolder != null
          ? picture
          : ColoredBox(color: coverPaper, child: picture);
      return widget.frame?.call(shown) ?? shown;
    },
    errorBuilder: (_, error, _) => _failure(error, wanted, reconnects),
  );

  /// What stands in the place of [wanted] after its load failed with [error].
  Widget _failure(Object error, _WantedPicture wanted, int reconnects) {
    _shown = null;
    _forHolder?.follow(null);
    if (error is CoverNotPrinted) {
      _failed = (picture: wanted, reconnects: null);
      return _plainPicture();
    }
    _failed = _begun;
    if (_begun?.reconnects != reconnects) {
      // Nothing else builds this again before the next return.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
    return widget.missing;
  }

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
