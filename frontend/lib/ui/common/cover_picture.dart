import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Loads a cover through the cache and fills its box with it: the thumbnail
/// that fits the width it is drawn at in physical pixels, decoded at most 2048
/// pixels wide and high.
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
    required this.missing,
  });

  /// Null for something without a cover.
  final int? coverArtId;

  /// The size of the picture; null for as much as there is room.
  final double? width;
  final double? height;

  final Widget loading;
  final Widget missing;

  @override
  ConsumerState<CoverPicture> createState() => _CoverPictureState();
}

class _CoverPictureState extends ConsumerState<CoverPicture> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
