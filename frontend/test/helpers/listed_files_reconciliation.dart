import 'dart:io';

import 'package:frontend/database/database.dart';
import 'package:frontend/services/download/download_reconciliation_service.dart';
import 'package:frontend/services/download/download_status_reader.dart';

/// A reconcile for which only [names] are in the downloads folder.
DownloadReconciliationService listedFilesReconciliation(
  AppDatabase db,
  Set<String> names,
) => DownloadReconciliationService(
  db: db,
  statusReader: DownloadStatusReader(),
  filesFolder: () async => Directory('/files'),
  fileExists: (path) async => names.contains(path),
);
