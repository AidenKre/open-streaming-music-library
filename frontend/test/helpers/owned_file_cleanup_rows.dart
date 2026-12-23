import 'dart:io';

import 'package:frontend/database/database.dart';
import 'package:frontend/services/storage/owned_file_cleanup.dart';

/// A clean-up that deletes nothing: its root is a folder that does not exist
/// and its file delete does nothing.
OwnedFileCleanup cleanupDeletingNothing(AppDatabase db) => OwnedFileCleanup(
  db: db,
  documentsDirectory: () async => Directory('/osml-test-no-downloads'),
  locks: OwnedPathLocks(),
  deleteFile: (_) async {},
);

/// The rows of the owned-file clean-up queue, oldest first, with only
/// [columns] (each test compares the columns it is about).
Future<List<Map<String, Object?>>> ownedFileCleanupRows(
  AppDatabase db,
  List<String> columns,
) async => [
  for (final r
      in await db
          .customSelect(
            'SELECT ${columns.join(', ')} FROM owned_file_cleanup ORDER BY id',
          )
          .get())
    r.data,
];

/// How many paths wait in the owned-file clean-up queue.
Future<int> pendingOwnedFileCleanups(AppDatabase db) async =>
    (await db
            .customSelect('SELECT COUNT(*) AS n FROM owned_file_cleanup')
            .getSingle())
        .read<int>('n');
