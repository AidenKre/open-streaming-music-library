import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/cover_picture.dart';

/// Displays cover art from the backend when [hasAlbumArt] is true and
/// [coverArtId] is non-null. Shows [fallback] while loading, on error, or when
/// either condition is not met. [CoverPicture] does the loading.
class CoverArtImage extends StatelessWidget {
  final bool hasAlbumArt;
  final int? coverArtId;
  final double? width;
  final double? height;
  final BorderRadius borderRadius;
  final Widget fallback;

  const CoverArtImage({
    super.key,
    required this.hasAlbumArt,
    required this.coverArtId,
    this.width,
    this.height,
    required this.borderRadius,
    required this.fallback,
  });

  @override
  Widget build(BuildContext context) {
    if (!hasAlbumArt || coverArtId == null) return fallback;
    return ClipRRect(
      borderRadius: borderRadius,
      child: CoverPicture(
        coverArtId,
        width: width,
        height: height,
        loading: fallback,
        missing: fallback,
      ),
    );
  }
}
