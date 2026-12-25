import 'dart:async';
import 'dart:io' show Directory, FileSystemException;
import 'dart:typed_data';

import 'package:file/file.dart' as file show FileSystem;
import 'package:file/file.dart' show File;
import 'package:file/local.dart';
import 'package:file/memory.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:path/path.dart' as p;

/// The width of a drawn picture in pixels and the characters in a row of it.
typedef DrawnCoverSize = ({int width, int columns});

/// The disk-cache key of the picture at [url] drawn in [style], [size] large. A
/// plain picture's key is the URL it is fetched from.
String coverCacheKey(
  String url, {
  CoverStyle style = CoverStyle.plain,
  DrawnCoverSize? size,
}) {
  if (style == CoverStyle.plain) return url;
  final drawn = '$url#${style.name}';
  return size == null ? drawn : '$drawn@${size.width}/${size.columns}';
}

/// The folder of the cached pictures, made inside the one that [_parent] gives.
class CoverFolder implements FileSystem {
  CoverFolder(this._parent, {file.FileSystem disk = const LocalFileSystem()})
    : _disk = disk;

  final Future<Directory> Function() _parent;
  final file.FileSystem _disk;
  late final Future<Directory> _parentFolder = _parent();

  @override
  Future<File> createFile(String name) async {
    final folder = _disk.directory(
      p.join((await _parentFolder).path, CoverDiskCache._key),
    );
    // Made anew each time: the system may delete it while the app runs.
    await folder.create(recursive: true);
    return folder.childFile(name);
  }
}

/// One cached picture: its index row, its file's path and the bytes it takes.
typedef _Entry = ({CacheObject object, String path, int bytes});

/// A picture on its way into the cache under [key].
class _Arrival {
  _Arrival(this.key);

  final String key;
  final _ended = Completer<void>();

  /// Whether the cache was cleared since this began.
  bool isOutdated = false;

  Future<void> get ended => _ended.future;
  void end() => _ended.complete();
}

/// The process-wide cover disk cache. Over [limitBytes], the least recently
/// used pictures go first, their files included; reading a picture (a fetch
/// served from disk, [getFileFromCache]) is a use. Entries of earlier runs
/// count. Size and limit hold once the event queue has drained after a call.
///
/// A picture still on its way when the cache is cleared is not kept. Who waits
/// for it gets it as a file in memory, and nobody who asks later gets it.
class CoverDiskCache extends CacheManager {
  /// [fileSystem] holds the pictures; [repo], their index, is the package's own
  /// for the platform unless given.
  CoverDiskCache({
    required FileService fileService,
    required FileSystem fileSystem,
    CacheInfoRepository? repo,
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
    FileSystem fileSystem,
  ) => Config(
    _key,
    fileService: fileService,
    // Without [fileSystem] the package would make its own folder too.
    repo: repo ?? Config(_key, fileSystem: fileSystem).repo,
    fileSystem: fileSystem,
    stalePeriod: _stalePeriod,
    maxNrOfCacheObjects: _maxFiles,
  );

  final int limitBytes;

  late final _ledger = _Ledger(this);
  final _arrivals = <_Arrival>{};

  /// How often the cache was cleared. Who makes a picture from a cached one
  /// sees by it whether that one has been cleared since.
  int get clears => _clears;
  int _clears = 0;

  /// The bytes of the cached pictures.
  Future<int> sizeInBytes() => _ledger.sizeInBytes();

  /// Deletes every cached picture, its file included. Downloaded covers are
  /// not part of the cache.
  Future<void> clear() => emptyCache();

  @override
  Future<File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) {
    final cacheKey = key ?? coverCacheKey(url);
    return _arrive(
      cacheKey,
      () => super.getSingleFile(url, key: cacheKey, headers: headers),
    );
  }

  /// Always reads the index, so a read counts as a use even for a picture the
  /// memory cache holds.
  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async => _outdatedArrival(key) == null
      ? super.getFileFromCache(key, ignoreMemCache: true)
      : null;

  @override
  Future<File> putFile(
    String url,
    Uint8List fileBytes, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) async {
    final cacheKey = key ?? coverCacheKey(url);
    final file = await _arrive(
      cacheKey,
      () => super.putFile(
        url,
        fileBytes,
        key: cacheKey,
        eTag: eTag,
        maxAge: maxAge,
        fileExtension: fileExtension,
      ),
    );
    await _ledger.settled;
    return file;
  }

  @override
  Future<void> emptyCache() {
    _clears++;
    for (final arrival in _arrivals) {
      arrival.isOutdated = true;
    }
    return _ledger.empty();
  }

  _Arrival? _outdatedArrival(String key) => _arrivals
      .where((arrival) => arrival.isOutdated && arrival.key == key)
      .firstOrNull;

  /// Runs [store], which puts the picture of [key] in the cache and gives its
  /// file. The package would let it share a download of the same key that began
  /// before a Clear, so it waits for the end of that one.
  Future<File> _arrive(String key, Future<File> Function() store) async {
    var outdated = _outdatedArrival(key);
    while (outdated != null) {
      await outdated.ended;
      outdated = _outdatedArrival(key);
    }
    final arrival = _Arrival(key);
    _arrivals.add(arrival);
    try {
      final file = await store();
      if (!arrival.isOutdated) {
        _ledger.settle(file).ignore();
        return file;
      }
      final copy = await _inMemory(file);
      await _ledger.remove(key, file);
      return copy;
    } finally {
      _arrivals.remove(arrival);
      arrival.end();
    }
  }

  /// A copy of [file]; [file] itself when Clear has already deleted it.
  static Future<File> _inMemory(File file) async {
    try {
      final bytes = await file.readAsBytes();
      return MemoryFileSystem().file(file.basename)..writeAsBytesSync(bytes);
    } on FileSystemException {
      return file;
    }
  }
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

  /// What a pass goes down to, so that it makes room for many more pictures.
  int get _lowMark => _cache.limitBytes * 9 ~/ 10;

  /// Ends when all that is queued now has run.
  Future<void> get settled => _queue;

  Future<int> sizeInBytes() => _queued(() async {
    await _rescan();
    return _total;
  });

  Future<void> empty() => _queued(() async {
    await _drop(await _cache.config.repo.getAllObjects());
    _sizes = {};
    _total = 0;
  });

  /// Removes the picture [key], just stored in [file].
  Future<void> remove(String key, File file) => _queued(() async {
    await _untilIndexed();
    final object = await _cache.config.repo.get(key);
    if (object != null) await _drop([object]);
    // Clear may have removed the row that the store meant to change.
    await _delete(file);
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

  /// The index is written after the store's future completes; the first turn of
  /// the event queue lets that land.
  Future<void> _untilIndexed() => Future<void>.delayed(Duration.zero);

  /// Only over the limit does a pass list and sort every picture. Never throws.
  Future<void> _evictIfOver() async {
    _evictQueued = false;
    try {
      if (_total <= _cache.limitBytes) return;
      await _untilIndexed();
      final entries = await _rescan();
      if (_total <= _cache.limitBytes) return;
      var kept = _total;
      final dropped = <CacheObject>[];
      for (final entry in entries) {
        if (kept <= _lowMark) break;
        dropped.add(entry.object);
        kept -= entry.bytes;
      }
      await _drop(dropped);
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

  /// Deletes the files side by side and then their rows with one write. The
  /// inherited store would look for the files on the real disk, not in this
  /// cache's file system.
  Future<void> _drop(List<CacheObject> objects) async {
    if (objects.isEmpty) return;
    final files = _cache.config.fileSystem;
    await Future.wait([
      for (final object in objects)
        files.createFile(object.relativePath).then(_delete),
    ]);
    await _cache.config.repo.deleteAll([
      for (final object in objects) object.id!,
    ]);
    _cache.store.emptyMemoryCache();
  }

  /// A file that is already gone is not an error: only its index row is left to
  /// remove.
  Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // Already gone.
    }
    final bytes = _sizes?.remove(file.path);
    if (bytes != null) _total -= bytes;
  }
}
