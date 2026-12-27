import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/cover_size.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/services/cover_cache.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:riverpod/riverpod.dart';

/// The process-wide disk cache, overridden at startup; null means no disk
/// cache.
final coverArtDiskCacheProvider = Provider<CoverDiskCache?>((ref) => null);

/// How often the connection has come back (offline to online) in this
/// scope. A cover tile whose load failed uses it as its retry counter, so it
/// loads again when the connection returns.
final coverArtReconnectsProvider = NotifierProvider<CoverArtReconnects, int>(
  CoverArtReconnects.new,
);

class CoverArtReconnects extends Notifier<int> {
  @override
  int build() {
    ref.listen<bool>(offlineModeProvider, (previous, next) {
      if (previous == true && !next) state++;
    });
    return 0;
  }
}

/// The most pixels a cover is decoded at, wide and high.
const maxDecodedCoverPixels = 2048;

/// Encapsulates all cover-art caching logic.
///
/// Consumers use this class to obtain image providers for widgets and to
/// resolve file-based URIs for the system media notification (audio service).
class CoverArtCacheManager implements LocalResettable {
  CoverArtCacheManager({
    required ApiClient api,
    BaseCacheManager? cache,
    LocalCoverArtStore? localStore,
    Map<String, String>? authHeaders,
    Future<bool> Function()? mayAttachToken,
  }) : _api = api,
       _cache = cache,
       _localStore = localStore,
       _authHeaders = authHeaders,
       _mayAttachToken = mayAttachToken;

  /// Creates a [CoverArtCacheManager] without a backing cache.
  /// Only for use in tests where the cache is not exercised.
  @visibleForTesting
  CoverArtCacheManager.noop({ApiClient? api})
    : _api = api,
      _cache = null,
      _localStore = null,
      _authHeaders = null,
      _mayAttachToken = null;

  final ApiClient? _api;
  final BaseCacheManager? _cache;
  final LocalCoverArtStore? _localStore;

  /// This scope's auth header, passed per call. It is never stored
  /// in the cache database, and cache keys stay token-free.
  final Map<String, String>? _authHeaders;

  /// Asked per request before the token is attached (the binding gate's
  /// permit). Null with a token present means no: fail closed.
  final Future<bool> Function()? _mayAttachToken;

  /// Fetches [url] through [cache]. Without an auth header: a plain fetch.
  /// With one: the disk cache is checked first and a still-valid hit is
  /// served without asking the permit (no fetch, so no token). Only when a
  /// fetch is needed does the token go out, and only when the permit says yes
  /// right now; otherwise nothing touches the network -- a stale file on disk
  /// is served, else this throws (callers already treat a failure as "no art").
  /// A stale file is also served when the fetch fails.
  Future<File> _fetch(BaseCacheManager cache, String url) async {
    final headers = _authHeaders;
    if (headers == null || headers.isEmpty) return _fetchOrStale(cache, url);
    final cached = await cache.getFileFromCache(coverCacheKey(url));
    if (cached != null && cached.validTill.isAfter(DateTime.now())) {
      return cached.file;
    }
    var may = false;
    try {
      may = await (_mayAttachToken?.call() ?? Future.value(false));
    } catch (_) {}
    if (may) return _fetchOrStale(cache, url, headers: headers);
    if (cached != null) return cached.file;
    throw StateError('cover art not available without the token');
  }

  Future<File> _fetchOrStale(
    BaseCacheManager cache,
    String url, {
    Map<String, String> headers = const {},
  }) async {
    try {
      return await cache.getSingleFile(url, headers: headers);
    } catch (_) {
      final stale = await cache.getFileFromCache(coverCacheKey(url));
      if (stale == null) rethrow;
      return stale.file;
    }
  }

  String _url(int coverArtId, {CoverSize? size}) =>
      _api?.coverArtUrl(coverArtId, size: size) ?? '/cover_art/$coverArtId';

  /// Returns an [ImageProvider] backed by the disk cache.
  ///
  /// With a [size] it is the server's thumbnail of that size, else the
  /// original picture; each is cached under its own URL. Without a disk cache
  /// it is loaded over the network.
  ///
  /// If the image has been downloaded locally (via [LocalCoverArtStore]) it is
  /// served from disk without a network request. Otherwise falls through to
  /// the network cache.
  ///
  /// Optional [cacheWidth] and [cacheHeight] are the box the image is to cover:
  /// it is decoded in its own proportions and no larger than that takes,
  /// instead of at full resolution. A different [retry] gives a different image
  /// key, so a load that failed is tried again instead of served from the image
  /// cache.
  ImageProvider imageProvider(
    int coverArtId, {
    int? cacheWidth,
    int? cacheHeight,
    int retry = 0,
    CoverSize? size,
  }) {
    final whole = _wholeImage(coverArtId, retry: retry, size: size);
    if (cacheWidth == null && cacheHeight == null) return whole;
    return _CoveringImage(whole, width: cacheWidth, height: cacheHeight);
  }

  ImageProvider _wholeImage(
    int coverArtId, {
    required int retry,
    required CoverSize? size,
  }) {
    final local = _localStore;
    if (local != null && local.has(coverArtId)) {
      return FileImage(local.fileFor(coverArtId));
    }
    final url = _url(coverArtId, size: size);
    final cache = _cache;
    return cache == null
        ? NetworkImage(url)
        : CoverArtImageProvider(url, () => _fetch(cache, url), retry: retry);
  }

  /// The key that cover [coverArtId] drawn in [style] is stored under, [size]
  /// large.
  String drawnCoverKey(
    int coverArtId, {
    required CoverStyle style,
    required DrawnCoverSize size,
  }) => coverCacheKey(_url(coverArtId), style: style, size: size);

  /// How often the disk cache was cleared, by [clear] or on its own.
  int get clears => switch (_cache) {
    CoverDiskCache(:final clears) => clears,
    _ => 0,
  };

  /// The file [storeDrawnCover] was given for [key]; null when there is none.
  Future<Uint8List?> drawnCover(String key) async {
    final stored = await _cache?.getFileFromCache(key);
    return stored?.file.readAsBytes();
  }

  /// Keeps [file], a drawn cover, in the disk cache, unless the cache was
  /// cleared since [clears] was [clearsBefore], read before its picture was
  /// loaded: that picture is then gone. The system's media controls never get
  /// it.
  Future<void> storeDrawnCover(
    String key,
    Uint8List file, {
    required int clearsBefore,
  }) async {
    if (clearsBefore != clears) return;
    await _cache?.putFile(key, file);
  }

  Future<void> clear() async {
    await _cache?.emptyCache();
    await _localStore?.clear();
  }

  // --- LocalResettable -------------------------------------------------------
  @override
  int get resetPriority => ResetPriority.clearCaches;

  @override
  Future<void> resetLocalState() => clear();

  /// The `file://` URI of locally downloaded art, known without waiting;
  /// null when it isn't stored locally (then use [resolveArtUri]).
  Uri? localArtUri(int coverArtId) {
    final local = _localStore;
    if (local == null || !local.has(coverArtId)) return null;
    return Uri.file(local.fileFor(coverArtId).path);
  }

  /// Resolves the best available [Uri] for [MediaItem.artUri].
  ///
  /// Returns a `file://` URI when the image is stored locally, cached, or can
  /// be fetched into the cache with the auth header. Never a network URL (the
  /// OS cannot send the header): `null` when the track has no cover art, there
  /// is no cache, or the fetch fails.
  Future<Uri?> resolveArtUri({
    required bool hasAlbumArt,
    required int? coverArtId,
  }) async {
    if (!hasAlbumArt || coverArtId == null) return null;

    final local = localArtUri(coverArtId);
    if (local != null) return local;

    final url = _url(coverArtId);
    final cache = _cache;
    if (cache != null) {
      final fileInfo = await cache.getFileFromCache(coverCacheKey(url));
      if (fileInfo != null) return Uri.file(fileInfo.file.path);
      try {
        final file = await _fetch(cache, url);
        return Uri.file(file.path);
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}

/// Decodes an image in its own proportions, just large enough to cover [width]
/// by [height]; a plain [ResizeImage] squeezes it to exactly that. It is never
/// enlarged, nor wider or higher than [maxDecodedCoverPixels].
class _CoveringImage extends ResizeImage {
  const _CoveringImage(super.imageProvider, {super.width, super.height});

  @override
  ImageStreamCompleter loadImage(
    ResizeImageKey key,
    ImageDecoderCallback decode,
  ) => super.loadImage(
    key,
    (buffer, {getTargetSize}) => decode(buffer, getTargetSize: _decodedSize),
  );

  ui.TargetImageSize _decodedSize(int fullWidth, int fullHeight) {
    final toCover = math.max(
      (width ?? 0) / fullWidth,
      (height ?? 0) / fullHeight,
    );
    final longest = math.max(fullWidth, fullHeight);
    final scale = [
      toCover,
      1.0,
      maxDecodedCoverPixels / longest,
    ].reduce(math.min);
    int scaled(int length) => math.max(1, (length * scale).round());
    return ui.TargetImageSize(
      width: scaled(fullWidth),
      height: scaled(fullHeight),
    );
  }
}

/// An [ImageProvider] that loads images through [BaseCacheManager].
///
/// On first request the image is fetched from the network and stored in the
/// disk cache. Subsequent requests serve the cached file directly.
@visibleForTesting
class CoverArtImageProvider extends ImageProvider<CoverArtImageProvider> {
  final String url;

  /// Loads the file (decides per call whether the token may be sent). Not
  /// part of identity ([==], [hashCode]), so the image cache key stays
  /// token-free.
  final Future<File> Function() load;

  /// Part of identity: a new value is a new image-cache key (a retry).
  final int retry;

  const CoverArtImageProvider(this.url, this.load, {this.retry = 0});

  @override
  ImageStreamCompleter loadImage(
    CoverArtImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(decode),
      scale: 1.0,
    );
  }

  Future<ui.Codec> _loadAsync(ImageDecoderCallback decode) async {
    final file = await load();
    final bytes = await file.readAsBytes();
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  @override
  Future<CoverArtImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  bool operator ==(Object other) =>
      other is CoverArtImageProvider &&
      other.url == url &&
      other.retry == retry;

  @override
  int get hashCode => Object.hash(url, retry);

  @override
  String toString() => 'CoverArtImageProvider($url, retry: $retry)';
}
