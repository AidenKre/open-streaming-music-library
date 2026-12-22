import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/services/storage/owned_file_cleanup.dart';
import 'package:frontend/services/sync_service.dart';

import 'owned_file_cleanup_rows.dart';

/// The real [SyncService] over [db] and [api], bound to [bindingToken]. By
/// default it deletes no file ([cleanupDeletingNothing]).
SyncService testSyncService(
  AppDatabase db,
  TracksApi api,
  String bindingToken, {
  QueueRepository? queueRepository,
  OwnedFileCleanup? ownedFileCleanup,
  Future<void> Function(Iterable<int> ids, Future<bool> Function(int id) inUse)?
  removeUnusedCovers,
}) => SyncService(
  db: db,
  api: api,
  queueRepository: queueRepository ?? QueueRepository(db),
  bindingToken: bindingToken,
  ownedFileCleanup: ownedFileCleanup ?? cleanupDeletingNothing(db),
  removeUnusedCovers: removeUnusedCovers,
);
