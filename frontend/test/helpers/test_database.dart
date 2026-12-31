import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:path/path.dart' as p;

/// The file on disk of the download a row names, in the files folder [files].
File disk(Directory files, String name) =>
    File(p.join(files.path, 'tracks', name));

extension StoredName on File {
  /// What a row stores for this downloaded file.
  String get name => p.basename(path);
}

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
  final memory = NativeDatabase.memory();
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
