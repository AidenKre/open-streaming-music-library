import 'dart:async';
import 'dart:typed_data';

import 'package:file/file.dart' as fs;
import 'package:file/memory.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/cover_cache.dart';

/// The app's cover cache, of at most [limit] bytes, with its files, its index
/// and the server in memory.
class MemoryCoverCache {
  MemoryCoverCache({
    this.limit = 150 * 1000 * 1000,
    int Function(String url)? lengthOf,
  }) : server = FakeCoverServer(lengthOf: lengthOf);

  final int limit;
  final FakeCoverServer server;
  final files = MemoryCoverFiles();
  final index = MemoryCoverIndex();
  late final CoverDiskCache cache = open();

  /// Another cache over the same files and index: the next run of the app.
  CoverDiskCache open() => CoverDiskCache(
    repo: index,
    fileSystem: files,
    fileService: server,
    limitBytes: limit,
  );

  Future<void> fetch(String url, [CoverDiskCache? from]) async {
    await (from ?? cache).getSingleFile(url);
    await pumpEventQueue();
  }

  Future<void> put(String url, int length) async {
    await cache.putFile(url, Uint8List(length), key: url);
    await pumpEventQueue();
  }

  Future<bool> holds(String key) async =>
      await cache.getFileFromCache(key) != null;
}

/// The cache's files, in memory.
class MemoryCoverFiles implements FileSystem {
  MemoryCoverFiles() {
    disk.directory(_folder).createSync(recursive: true);
  }

  static const _folder = '/covers';
  final disk = MemoryFileSystem();

  @override
  Future<fs.File> createFile(String name) async => disk.file('$_folder/$name');

  /// What the cached files take, whatever the cache believes.
  int get bytes => disk
      .directory(_folder)
      .listSync()
      .whereType<fs.File>()
      .fold(0, (sum, file) => sum + file.lengthSync());
}

/// The cache's index, in memory. "Last used" is counted, not timed, and no
/// entry is ever old.
class MemoryCoverIndex implements CacheInfoRepository {
  final _entries = <String, CacheObject>{};

  /// How often the whole index was read.
  int fullReads = 0;

  /// How many entries each delete was asked to remove, in order.
  final deletes = <int>[];

  int _ids = 0;
  int _uses = 0;

  CacheObject _store(CacheObject object, int id, bool touch) {
    final stored = CacheObject(
      object.url,
      key: object.key,
      relativePath: object.relativePath,
      validTill: object.validTill,
      eTag: object.eTag,
      id: id,
      length: object.length,
      touched: touch
          ? DateTime(2100).add(Duration(seconds: ++_uses))
          : object.touched,
    );
    return _entries[object.key] = stored;
  }

  @override
  Future<CacheObject> insert(
    CacheObject cacheObject, {
    bool setTouchedToNow = true,
  }) async => _store(
    cacheObject,
    _entries[cacheObject.key]?.id ?? ++_ids,
    setTouchedToNow,
  );

  @override
  Future<int> update(
    CacheObject cacheObject, {
    bool setTouchedToNow = true,
  }) async {
    // As in the database, an entry that was deleted does not come back.
    if (!_entries.values.any((entry) => entry.id == cacheObject.id)) return 0;
    _store(cacheObject, cacheObject.id!, setTouchedToNow);
    return 1;
  }

  @override
  Future<dynamic> updateOrInsert(CacheObject cacheObject) =>
      cacheObject.id == null ? insert(cacheObject) : update(cacheObject);

  @override
  Future<CacheObject?> get(String key) async => _entries[key];

  @override
  Future<int> delete(int id) => deleteAll([id]);

  @override
  Future<int> deleteAll(Iterable<int> ids) async {
    final gone = ids.toSet();
    deletes.add(gone.length);
    final before = _entries.length;
    _entries.removeWhere((_, object) => gone.contains(object.id));
    return before - _entries.length;
  }

  @override
  Future<List<CacheObject>> getAllObjects() async {
    fullReads++;
    return _entries.values.toList();
  }

  @override
  Future<List<CacheObject>> getObjectsOverCapacity(int capacity) async => [];

  @override
  Future<List<CacheObject>> getOldObjects(Duration maxAge) async => [];

  @override
  Future<bool> open() async => true;

  @override
  Future<bool> close() async => true;

  @override
  Future<bool> exists() async => true;

  @override
  Future<void> deleteDataFile() async => _entries.clear();
}

/// The server: answers each URL with as many bytes as [lengthOf] says when it
/// is asked, and records requests. While it [holds], an answer waits for
/// [answerNext].
class FakeCoverServer extends FileService {
  FakeCoverServer({int Function(String url)? lengthOf})
    : lengthOf = lengthOf ?? ((_) => 40);

  final int Function(String url) lengthOf;
  final requests = <({String url, Map<String, String>? headers})>[];

  /// Whether the answer to a request that comes now waits.
  bool holds = false;
  final _held = <Completer<void>>[];

  List<String> get urls => [for (final r in requests) r.url];

  /// How many answers wait.
  int get held => _held.length;

  /// Sends the answer that has waited longest.
  void answerNext() => _held.removeAt(0).complete();

  /// Breaks off the request that has waited longest.
  void failNext() =>
      _held.removeAt(0).completeError(StateError('the server is not reached'));

  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    requests.add((url: url, headers: headers));
    final response = _CoverResponse(lengthOf(url));
    if (holds) {
      final turn = Completer<void>();
      _held.add(turn);
      await turn.future;
    }
    return response;
  }
}

class _CoverResponse implements FileServiceResponse {
  _CoverResponse(this.length);
  final int length;

  @override
  int get statusCode => 200;
  @override
  Stream<List<int>> get content => Stream.value(List<int>.filled(length, 7));
  @override
  int? get contentLength => length;
  @override
  DateTime get validTill => DateTime(2100);
  @override
  String? get eTag => null;
  @override
  String get fileExtension => '.jpg';
}
