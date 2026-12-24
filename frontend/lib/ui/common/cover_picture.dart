import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/cover_size.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';

import 'printed_cover.dart';

/// Loads a cover through the cache and fills its box with it; what sticks out
/// of the box is cut off. It loads the thumbnail that fits the width it is
/// drawn at in physical pixels, and decodes it at most [maxDecodedCoverPixels]
/// wide and high.
///
/// Until the picture is there it shows [loading], also after a change of
/// [coverArtId] or of the size. Without an id, and after a load that failed, it
/// shows [missing]. A load that failed is tried again when the connection
/// returns; others are not.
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

/// A cover and the size it is decoded at.
typedef _WantedPicture = ({int coverArtId, int? width, int? height});

class _CoverPictureState extends ConsumerState<CoverPicture> {
  /// Gives a new load of the same cover a key of its own.
  int _retry = 0;

  /// What failed to load and how often the connection had returned by then,
  /// null when what is shown now did not fail.
  ({_WantedPicture picture, int reconnects})? _failed;

  /// Names the [Image]. One that failed shows its failure until it gets a
  /// picture, whichever it is to load, so another has to take its place.
  Key _imageKey = UniqueKey();

  /// Leaves a failure behind when [wanted] is another picture, or when the
  /// connection has returned since.
  void _prepareLoad(_WantedPicture wanted, {required int reconnects}) {
    final failed = _failed;
    if (failed == null) return;
    if (failed.picture == wanted) {
      if (reconnects == failed.reconnects) return;
      _retry = reconnects;
    }
    _failed = null;
    _imageKey = UniqueKey();
  }

  @override
  Widget build(BuildContext context) {
    final coverArtId = widget.coverArtId;
    if (coverArtId == null) return widget.missing;

    final reconnects = ref.watch(coverArtReconnectsProvider);
    final covers = ref.watch(coverArtCacheProvider);
    final pixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;

    return LayoutBuilder(
      builder: (_, room) {
        final width = widget.width ?? _finite(room.maxWidth);
        final height = widget.height ?? _finite(room.maxHeight);
        final decodedWidth = _decodedPixels(width, pixelRatio);
        final decodedHeight = _decodedPixels(height, pixelRatio);
        final wanted = (
          coverArtId: coverArtId,
          width: decodedWidth,
          height: decodedHeight,
        );
        _prepareLoad(wanted, reconnects: reconnects);
        return Image(
          key: _imageKey,
          image: covers.imageProvider(
            coverArtId,
            cacheWidth: decodedWidth,
            cacheHeight: decodedHeight,
            retry: _retry,
            size: CoverSize.forWidth(decodedWidth),
          ),
          width: width,
          height: height,
          fit: BoxFit.cover,
          // Neither builder calls setState: they run during a build.
          frameBuilder: (_, picture, frame, wasThereAtOnce) {
            if (!wasThereAtOnce && frame == null) return widget.loading;
            _failed = null;
            return widget.frame?.call(picture) ?? picture;
          },
          errorBuilder: (_, _, _) {
            _failed = (picture: wanted, reconnects: reconnects);
            return widget.missing;
          },
        );
      },
    );
  }
}

double? _finite(double length) => length.isFinite && length > 0 ? length : null;

int? _decodedPixels(double? length, double pixelRatio) => length == null
    ? null
    : (length * pixelRatio).ceil().clamp(1, maxDecodedCoverPixels);
