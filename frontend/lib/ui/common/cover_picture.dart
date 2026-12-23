import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/cover_size.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';

/// Loads a cover through the cache and fills its box with it; what sticks out
/// of the box is cut off. It loads the thumbnail that fits the width it is
/// drawn at in physical pixels, and decodes it at most [maxDecodedCoverPixels]
/// wide and high.
///
/// Until the picture is there it shows [loading], also after a change of
/// [coverArtId]. Without an id, and after a load that failed, it shows
/// [missing]. A load that failed is tried again when the connection returns;
/// others are not.
class CoverPicture extends ConsumerStatefulWidget {
  const CoverPicture(
    this.coverArtId, {
    super.key,
    this.width,
    this.height,
    required this.loading,
    this.frame,
    required this.missing,
  });

  /// Null for something without a cover.
  final int? coverArtId;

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

class _CoverPictureState extends ConsumerState<CoverPicture> {
  /// Tells the loads of one cover apart in the image cache, which keeps a load
  /// that failed.
  int _retry = 0;

  bool _failed = false;

  /// Names the [Image]. One that failed shows its failure until it gets a
  /// picture, whichever it is to load, so another has to take its place.
  Key _imageKey = UniqueKey();

  void _leaveFailure() {
    if (!_failed) return;
    _failed = false;
    _imageKey = UniqueKey();
  }

  @override
  void didUpdateWidget(CoverPicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverArtId != widget.coverArtId) _leaveFailure();
  }

  @override
  Widget build(BuildContext context) {
    final coverArtId = widget.coverArtId;
    if (coverArtId == null) return widget.missing;

    final reconnects = ref.watch(coverArtReconnectsProvider);
    if (_failed && reconnects != _retry) {
      _retry = reconnects;
      _leaveFailure();
    }
    final covers = ref.watch(coverArtCacheProvider);
    final pixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;

    return LayoutBuilder(
      builder: (_, room) {
        final width = widget.width ?? _finite(room.maxWidth);
        final height = widget.height ?? _finite(room.maxHeight);
        final decodedWidth = _decodedPixels(width, pixelRatio);
        return Image(
          key: _imageKey,
          image: covers.imageProvider(
            coverArtId,
            cacheWidth: decodedWidth,
            cacheHeight: _decodedPixels(height, pixelRatio),
            retry: _retry,
            size: CoverSize.forWidth(decodedWidth),
          ),
          width: width,
          height: height,
          fit: BoxFit.cover,
          frameBuilder: (_, picture, frame, wasThereAtOnce) =>
              wasThereAtOnce || frame != null
              ? widget.frame?.call(picture) ?? picture
              : widget.loading,
          errorBuilder: (_, _, _) {
            // No setState: this runs during a build.
            _failed = true;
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
