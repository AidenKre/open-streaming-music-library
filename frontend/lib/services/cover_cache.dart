import 'dart:typed_data';

import 'package:file/file.dart' show File;
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:frontend/services/settings_service.dart';

/// About 150 MB.
const int coverCacheLimitBytes = 150 * 1000 * 1000;

/// The app's `Config.maxNrOfCacheObjects`: the limit is on bytes, so the count
/// (200 by default) must be out of reach.
const int coverCacheMaxFiles = 1 << 20;

/// For scroll views of covers: they build one screen past the visible one, so
/// those covers load ahead and no others.
const ScrollCacheExtent coverScrollCacheExtent = ScrollCacheExtent.viewport(1);

/// A thumbnail the server makes of a cover (`?size=` on the cover's URL).
enum CoverSize {
  small(128),
  large(512);

  const CoverSize(this.pixels);
  final int pixels;

  /// The thumbnail for a cover drawn [physicalPixels] wide: [small] up to its
  /// own width, else [large]. An unknown (null) width gets [large].
  static CoverSize forWidth(int? physicalPixels) =>
      physicalPixels != null && physicalPixels <= CoverSize.small.pixels
      ? CoverSize.small
      : CoverSize.large;
}

/// The disk-cache key of a picture of the cover at [url] (the URL without a
/// size): one per cover, [size] and [style]. A null [size] is the original
/// picture. A plain picture's key is the URL it is fetched from: [url] for the
/// original, `url?size=128` for a thumbnail.
String coverCacheKey(
  String url, {
  CoverSize? size,
  CoverStyle style = CoverStyle.plain,
}) {
  final sized = size == null ? url : '$url?size=${size.pixels}';
  return style == CoverStyle.plain ? sized : '$sized#${style.name}';
}

/// The covers kept on disk, at most [limitBytes] of them.
abstract interface class CoverCache {
  int get limitBytes;

  /// The bytes of the cached pictures.
  Future<int> sizeInBytes();

  /// Deletes every cached picture, its file included. Downloaded covers are
  /// not part of the cache.
  Future<void> clear();
}

/// The process-wide cover disk cache. Over [limitBytes], the least recently
/// used pictures go first, their files included; reading a picture (a fetch
/// served from disk, [getFileFromCache]) is a use. Entries of earlier runs
/// count. Size and limit hold once the event queue has drained after a call.
///
///
/// What the inherited [CacheManager] does not do:
/// - [CacheManager.emptyCache] leaves the files on disk, so it must delete them
///   here: it is what [clear] and the app's reset rely on.
/// - A download and [putFile] reach [Config.repo] only after their future has
///   completed.
/// - [CacheObject.length] is null after [putFile]: the file has the size.
/// - `touched` in the repo moves only on a read that goes to the repo
///   (`ignoreMemCache`), not on a memory hit.
class CoverDiskCache extends CacheManager implements CoverCache {
  CoverDiskCache(super.config, {this.limitBytes = coverCacheLimitBytes});

  @override
  final int limitBytes;

  @override
  Future<int> sizeInBytes() async {
    var total = 0;
    for (final entry in await _entries()) {
      total += entry.bytes;
    }
    return total;
  }

  @override
  Future<void> clear() => emptyCache();

  @override
  Future<File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async {
    final file = await super.getSingleFile(url, key: key, headers: headers);
    await _evict();
    return file;
  }

  /// Always reads the index, so a read counts as a use even for a picture the
  /// memory cache holds.
  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) => super.getFileFromCache(key, ignoreMemCache: true);

  @override
  Future<File> putFile(
    String url,
    Uint8List fileBytes, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) async {
    final file = await super.putFile(
      url,
      fileBytes,
      key: key,
      eTag: eTag,
      maxAge: maxAge,
      fileExtension: fileExtension,
    );
    await _evict();
    return file;
  }

  @override
  Future<void> emptyCache() async {
    for (final object in await config.repo.getAllObjects()) {
      await _drop(object);
    }
  }

  /// Least recently used first, with the bytes each picture's file takes.
  Future<List<({CacheObject object, int bytes})>> _entries() async {
    final objects = (await config.repo.getAllObjects()).toList()
      ..sort((a, b) => _touched(a).compareTo(_touched(b)));
    return [
      for (final object in objects)
        (object: object, bytes: await _bytesOf(object)),
    ];
  }

  static DateTime _touched(CacheObject object) =>
      object.touched ?? DateTime.fromMillisecondsSinceEpoch(0);

  Future<int> _bytesOf(CacheObject object) async {
    final file = await config.fileSystem.createFile(object.relativePath);
    return await file.exists() ? await file.length() : 0;
  }

  /// The inherited store deletes files from the real disk, not from this
  /// cache's file system, so the file is deleted here.
  Future<void> _drop(CacheObject object) async {
    final file = await config.fileSystem.createFile(object.relativePath);
    if (await file.exists()) await file.delete();
    await store.removeCachedFile(object);
  }

  /// The index is written after the store's future completes, so the first
  /// turn of the event queue lets that land before the entries are counted.
  Future<void> _evict() async {
    await Future<void>.delayed(Duration.zero);
    final entries = await _entries();
    var total = 0;
    for (final entry in entries) {
      total += entry.bytes;
    }
    for (final entry in entries) {
      if (total <= limitBytes) return;
      await _drop(entry.object);
      total -= entry.bytes;
    }
  }
}
