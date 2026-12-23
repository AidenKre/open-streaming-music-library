import 'dart:convert';

import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/services/storage/owned_file_cleanup.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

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

/// One sync by the real [SyncService], bound to [bindingToken], that is
/// answered with one page holding [entries] of the change stream. Any request
/// but the one for changes fails.
Future<SyncResult> syncEntries(
  AppDatabase db,
  String bindingToken,
  List<Map<String, Object?>> entries, {
  QueueRepository? queueRepository,
}) {
  final api = testApiClient(
    'http://test',
    MockClient((request) async {
      if (request.url.path != '/changes') {
        throw StateError('Unexpected sync request: ${request.url}');
      }
      return http.Response(
        jsonEncode({
          'changes': entries,
          'nextCursor': null,
          'latestRevision': entries.last['revision'],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );
  return testSyncService(
    db,
    TracksApi(api: api),
    bindingToken,
    queueRepository: queueRepository,
  ).syncChanges();
}
