import 'dart:io' show FileSystemException;
import 'dart:typed_data';

import 'package:file/file.dart' show File;
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:frontend/services/settings_service.dart';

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

/// One cached picture: its index row, its file's path and the bytes it takes.
typedef _Entry = ({CacheObject object, String path, int bytes});

/// The process-wide cover disk cache. Over [limitBytes], the least recently
/// used pictures go first, their files included; reading a picture (a fetch
/// served from disk, [getFileFromCache]) is a use. Entries of earlier runs
/// count. Size and limit hold once the event queue has drained after a call.
class CoverDiskCache extends CacheManager implements CoverCache {
  /// The app gives only [fileService]; [repo] and [fileSystem] are the
  /// package's own for the platform unless given.
  CoverDiskCache({
    required FileService fileService,
    CacheInfoRepository? repo,
    FileSystem? fileSystem,
    this.limitBytes = 150 * 1000 * 1000,
  }) : super(_configOf(fileService, repo, fileSystem));

  static const _key = DefaultCacheManager.key;

  /// The package's own cleanup drops index rows unused for this long, but
  /// leaves their files on disk where the size and Clear cannot see them. So
  /// it is set out of reach: this cache alone removes pictures.
  static const _stalePeriod = Duration(days: 36500);

  /// Out of reach too (the package's default is 200): the limit is on bytes.
  static const _maxFiles = 1 << 20;

  static Config _configOf(
    FileService fileService,
    CacheInfoRepository? repo,
    FileSystem? fileSystem,
  ) {
    late final platform = Config(_key);
    return Config(
      _key,
      fileService: fileService,
      repo: repo ?? platform.repo,
      fileSystem: fileSystem ?? platform.fileSystem,
      stalePeriod: _stalePeriod,
      maxNrOfCacheObjects: _maxFiles,
    );
  }

  @override
  final int limitBytes;

  @override
  Future<int> sizeInBytes() => _ledgerOf(this).sizeInBytes();

  @override
  Future<void> clear() => emptyCache();

  @override
  Future<File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async {
    final file = await super.getSingleFile(url, key: key, headers: headers);
    _ledgerOf(this).settle(file).ignore();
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
    await _ledgerOf(this).settle(file);
    return file;
  }

  @override
  Future<void> emptyCache() => _ledgerOf(this).empty();
}

/// The state of one [CoverDiskCache]: the running total of its pictures and
/// the passes that keep it under the limit. Passes run one at a time, so two
/// never pick the same pictures or delete the same file.
class _Ledger {
  _Ledger(this._cache);

  final CoverDiskCache _cache;
  Future<void> _queue = Future<void>.value();

  /// The bytes of each picture by file path. Kept by stores, drops and Clear;
  /// null until the first scan of the index.
  Map<String, int>? _sizes;

  /// Each picture's file path by the name the index gives it, so that a pass
  /// asks the file system only about pictures it has not met.
  final _paths = <String, String>{};

  /// The sum of [_sizes]. It only decides whether a pass runs; a pass rescans
  /// and sets it exactly.
  int _total = 0;

  /// True from the moment an eviction pass is queued until it starts.
  bool _evictQueued = false;

  Future<int> sizeInBytes() => _queued(() async {
    await _rescan();
    return _total;
  });

  Future<void> empty() => _queued(() async {
    for (final object in await _cache.config.repo.getAllObjects()) {
      await _drop(object);
    }
    _sizes = {};
    _total = 0;
  });

  /// Records the picture [file] just served or stored, then queues an eviction
  /// pass when over the limit. Never throws: a failed record is forgotten, so
  /// the next pass rescans the index instead of trusting the running total.
  Future<void> settle(File file) => _queued(() async {
    try {
      if (_sizes == null) await _rescan();
      final sizes = _sizes!;
      final bytes = await _lengthOf(file);
      _total += bytes - (sizes[file.path] ?? 0);
      sizes[file.path] = bytes;
    } catch (_) {
      _sizes = null;
      return;
    }
    if (_total > _cache.limitBytes) _queueEviction();
  });

  Future<T> _queued<T>(Future<T> Function() operation) {
    final run = _queue.then((_) => operation());
    _queue = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  /// One pass serves every settle queued before it starts: records queued
  /// behind a pending pass are counted by it, so they queue none of their own.
  void _queueEviction() {
    if (_evictQueued) return;
    _evictQueued = true;
    _queued(_evictIfOver).ignore();
  }

  /// Only over the limit does a pass list and sort every picture. Never throws.
  Future<void> _evictIfOver() async {
    _evictQueued = false;
    try {
      if (_total <= _cache.limitBytes) return;
      // The index is written after the store's future completes, so the first
      // turn of the event queue lets that land before the entries are listed.
      await Future<void>.delayed(Duration.zero);
      final entries = await _rescan();
      for (final entry in entries) {
        if (_total <= _cache.limitBytes) return;
        await _drop(entry.object);
      }
    } catch (_) {
      _sizes = null;
    }
  }

  /// Lists every picture, least recently used first, and resets [_sizes] and
  /// [_total]. A picture already met is not looked up on disk again.
  Future<List<_Entry>> _rescan() async {
    final known = _sizes ?? const <String, int>{};
    final objects = (await _cache.config.repo.getAllObjects()).toList()
      ..sort((a, b) => _touched(a).compareTo(_touched(b)));
    final paths = await Future.wait([
      for (final object in objects) _pathOf(object.relativePath),
    ]);
    final bytes = await Future.wait([
      for (var i = 0; i < objects.length; i++)
        _bytesOf(objects[i].relativePath, paths[i], known),
    ]);
    final entries = [
      for (var i = 0; i < objects.length; i++)
        (object: objects[i], path: paths[i], bytes: bytes[i]),
    ];
    _sizes = {for (final entry in entries) entry.path: entry.bytes};
    _total = entries.fold(0, (sum, entry) => sum + entry.bytes);
    return entries;
  }

  Future<String> _pathOf(String name) async =>
      _paths[name] ??= (await _cache.config.fileSystem.createFile(name)).path;

  Future<int> _bytesOf(
    String name,
    String path,
    Map<String, int> known,
  ) async =>
      known[path] ??
      await _lengthOf(await _cache.config.fileSystem.createFile(name));

  static DateTime _touched(CacheObject object) =>
      object.touched ?? DateTime.fromMillisecondsSinceEpoch(0);

  /// From the file: [CacheObject.length] is null after [putFile]. A file that
  /// is already gone takes no bytes.
  static Future<int> _lengthOf(File file) async {
    try {
      return await file.length();
    } on FileSystemException {
      return 0;
    }
  }

  /// The inherited store deletes files from the real disk, not from this
  /// cache's file system, so the file is deleted here. A file that is already
  /// gone is not an error: only its index row is left to remove.
  Future<void> _drop(CacheObject object) async {
    final file = await _cache.config.fileSystem.createFile(object.relativePath);
    try {
      await file.delete();
    } on FileSystemException {
      // Already gone.
    }
    await _cache.store.removeCachedFile(object);
    final bytes = _sizes?.remove(file.path);
    if (bytes != null) _total -= bytes;
  }
}

final _ledgers = Expando<_Ledger>();

_Ledger _ledgerOf(CoverDiskCache cache) => _ledgers[cache] ??= _Ledger(cache);
