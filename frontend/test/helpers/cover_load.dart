import 'package:frontend/providers/cover_art_cache_manager.dart';

/// Starts loading the original cover [coverArtId] as a tile does, without
/// waiting for it; a failed load is dropped.
void startCoverLoad(CoverArtCacheManager covers, int coverArtId) {
  final picture = covers.imageProvider(coverArtId) as CoverArtImageProvider;
  picture.load().ignore();
}
