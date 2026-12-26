import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/download/download_reconciliation_service.dart';
import 'package:frontend/services/download/download_status_reader.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/storage/owned_file_cleanup.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

final _firstEnd = DateTime.utc(2026, 3, 4, 5, 6, 7);
final _secondEnd = DateTime.utc(2026, 3, 4, 6, 6, 7);

late FakeClock _clock;
late AppDatabase _db;
late ProviderContainer _scope;

/// Answers whether the file at a path exists.
late bool Function(String path) _exists;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    _clock = FakeClock(startUtcMs: _firstEnd.millisecondsSinceEpoch);
    _db = testDatabase();
    _scope = testContainer(
      db: _db,
      clock: _clock,
      offline: true,
      overrides: [
        coverArtDirectoryProvider.overrideWithValue(Directory('/covers')),
        downloadDirectoryProvider.overrideWithValue(
          () async => Directory('/downloads'),
        ),
      ],
    );
    _exists = (_) => true;
    await _db
        .into(_db.tracks)
        .insert(
          TracksCompanion.insert(
            uuidId: 'a',
            createdAt: 0,
            lastUpdated: 0,
            revision: 1,
            filePath: const Value('/dl/a.m4a'),
          ),
        );
  });

  _checkTests();
}

DownloadReconciliationService _service() {
  final reader = DownloadStatusReader();
  addTearDown(reader.dispose);
  return DownloadReconciliationService(
    db: _db,
    statusReader: reader,
    locks: OwnedPathLocks(),
    fileExists: (path) async => _exists(path),
    startRun: () =>
        _scope.read(lastSyncsProvider.notifier).start(SyncJob.downloadCheck),
  );
}

Future<LastSyncs> _known() => _scope.read(lastSyncsProvider.future);

LastSyncs _checkedAt(DateTime time) =>
    LastSyncs(endedAt: {SyncJob.downloadCheck: time});

void _checkTests() {
  test('a check of the downloads has its time kept when nothing was missing '
      'and when something was', () async {
    final service = _service();

    expect(await service.reconcile(), isFalse);
    expect(await _known(), _checkedAt(_firstEnd));

    _clock.advance(const Duration(hours: 1));
    _exists = (_) => false;
    expect(await service.reconcile(), isTrue);
    expect(await _known(), _checkedAt(_secondEnd));
  });

  test('a check that threw and the check of a single file leave the earlier '
      'time', () async {
    final service = _service();
    await service.reconcile();
    _clock.advance(const Duration(hours: 1));

    _exists = (_) => throw const FileSystemException('EIO');
    await expectLater(service.reconcile(), throwsA(isA<FileSystemException>()));
    expect(await _known(), _checkedAt(_firstEnd));

    _exists = (_) => false;
    expect(await service.reconcileTrack('a'), isTrue);
    expect(await _known(), _checkedAt(_firstEnd));
  });

  test("the app's own check of the downloads has its time kept", () async {
    await _db.delete(_db.tracks).go();

    await _scope.read(downloadReconciliationServiceProvider).reconcile();

    expect(await _known(), _checkedAt(_firstEnd));
  });
}
