import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, QueryRow, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/collection_ordering.dart';

/// An empty in-memory database for an [AppDatabase], with the SQL function the
/// app registers.
QueryExecutor memoryExecutor() =>
    NativeDatabase.memory(setup: registerSearchFunction);

/// [memoryExecutor] on [file].
QueryExecutor fileExecutor(File file) =>
    NativeDatabase(file, setup: registerSearchFunction);

/// [fileExecutor] in a background isolate, as the app opens its file.
QueryExecutor backgroundExecutor(File file) =>
    NativeDatabase.createInBackground(file, setup: registerSearchFunction);

/// A fresh in-memory [AppDatabase], opened through the normal `onCreate`.
/// With [interceptor] every statement goes through it, once. With
/// [closeAtEnd] the close is registered as a teardown of the current case at
/// creation, so it runs after every teardown registered later (teardowns run
/// in reverse order). A database that something else closes passes
/// `closeAtEnd: false`.
AppDatabase testDatabase({
  QueryInterceptor? interceptor,
  bool closeAtEnd = true,
}) {
  final memory = memoryExecutor();
  final db = _TestAppDatabase(
    interceptor == null ? memory : memory.interceptWith(interceptor),
  );
  if (closeAtEnd) addTearDown(db.close);
  return db;
}

/// Every `close()` shares the first call's future, so a database closed by
/// its owner and again by the automatic teardown is closed once.
class _TestAppDatabase extends AppDatabase {
  _TestAppDatabase(super.e);

  Future<void>? _closing;

  @override
  Future<void> close() => _closing ??= super.close();
}

extension ListedArtists on AppDatabase {
  /// The artists in the order the app lists them.
  Stream<List<QueryRow>> watchArtistsByName({
    int? limit,
    bool downloadedOnly = false,
  }) => watchArtists(
    orderBy: CollectionOrdering.artistsByName,
    limit: limit,
    downloadedOnly: downloadedOnly,
  );
}

extension ServerRevisions on AppDatabase {
  /// The track [uuid] has changed on the server and is at [revision] there,
  /// a higher one than before, as a sync stores it.
  Future<void> raiseRevision(String uuid, int revision) =>
      (update(tracks)..where((t) => t.uuidId.equals(uuid))).write(
        TracksCompanion(revision: Value(revision)),
      );
}

extension WrittenRows on AppDatabase {
  /// How many rows this database has written since it was opened.
  Future<int> rowsWritten() async {
    final row = await customSelect('SELECT total_changes() AS n').getSingle();
    return row.read<int>('n');
  }
}

extension AlbumReads on AppDatabase {
  /// The first value of [watchAlbums].
  Future<List<QueryRow>> getAlbums({
    int? artistId,
    List<AlbumOrderParameter> orderBy = const [],
    int? limit,
    bool downloadedOnly = false,
  }) => watchAlbums(
    artistId: artistId,
    orderBy: orderBy,
    limit: limit,
    downloadedOnly: downloadedOnly,
  ).first;
}
