// Whether a complete library sync has ever ended well on this device.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  _restoredServerTest();
  _librarySyncOnlyTest();
}

/// A device bound to its server, with the mark that a restored server clears
/// set as [reconciled] says, on which no job has ended yet.
Future<ProviderContainer> _device({required bool reconciled}) async {
  SharedPreferences.setMockInitialValues({});
  final db = testDatabase();
  await seedTestBinding(db, reconciled: reconciled);
  final container = testContainer(db: db);
  container.listen(libraryCatalogSyncedProvider, (_, _) {});
  return container;
}

Future<void> _end(ProviderContainer device, SyncJob job) =>
    device.read(lastSyncsProvider.notifier).start(job).endedWell();

void _restoredServerTest() {
  test('a library sync that ended well counts, also without the mark that a '
      'restored server clears', () async {
    final device = await _device(reconciled: false);
    await _end(device, SyncJob.library);

    expect(await device.read(libraryCatalogSyncedProvider.future), isTrue);
  });
}

void _librarySyncOnlyTest() {
  test('only the end of a library sync counts, and is heard as soon as it is '
      'kept', () async {
    final device = await _device(reconciled: true);
    await _end(device, SyncJob.history);
    await _end(device, SyncJob.downloadCheck);
    expect(await device.read(libraryCatalogSyncedProvider.future), isFalse);

    await _end(device, SyncJob.library);
    expect(await device.read(libraryCatalogSyncedProvider.future), isTrue);
  });
}
