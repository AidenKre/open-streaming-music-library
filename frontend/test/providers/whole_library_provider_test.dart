import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/providers/whole_library_provider.dart';
import 'package:frontend/services/library_sync_status.dart';

import '../helpers/stub_track_sync.dart';
import '../helpers/test_container.dart';

void main() {
  _finishedSyncTests();
  _unfinishedSyncTests();
}

/// A device on which a complete sync has once finished, or not, as [synced]
/// says. The last sync is in the state [last].
Future<ProviderContainer> _device({
  required FutureOr<bool> synced,
  TrackSyncState last = const TrackSyncState(),
  bool offline = false,
}) async {
  final container = testContainer(
    offline: offline,
    overrides: [
      trackSyncProvider.overrideWith(() => RecordingTrackSync(initial: last)),
      libraryCatalogSyncedProvider.overrideWith((ref) => synced),
    ],
  );
  container.listen(hasWholeLibraryProvider, (_, _) {});
  await container.read(trackSyncProvider.future);
  await container.pump();
  return container;
}

void _finishedSyncTests() {
  const afterwards = {
    'nothing went on': (TrackSyncState(), true),
    'one track could not be refreshed': (
      TrackSyncState(error: 'refresh failed'),
      true,
    ),
    'another sync runs': (
      TrackSyncState(isSyncing: true, library: SyncingLine()),
      false,
    ),
    'another sync failed': (
      TrackSyncState(error: 'boom', library: SyncFailedLine()),
      false,
    ),
  };
  for (final MapEntry(key: name, value: (last, isWhole))
      in afterwards.entries) {
    for (final offline in [false, true]) {
      test('${offline ? 'offline' : 'online'}, after a complete sync since '
          'which $name, the library is ${isWhole ? '' : 'not '}known to be '
          'whole', () async {
        final device = await _device(
          synced: true,
          last: last,
          offline: offline,
        );
        expect(device.read(hasWholeLibraryProvider), isWhole);
      });
    }
  }
}

void _unfinishedSyncTests() {
  test('without a complete sync the library is not whole', () async {
    final device = await _device(synced: false);
    expect(device.read(hasWholeLibraryProvider), isFalse);
  });

  test('it is unknown until it is read whether a sync finished', () async {
    final read = Completer<bool>();
    final device = await _device(synced: read.future);
    expect(device.read(hasWholeLibraryProvider), isNull);

    read.complete(true);
    await device.read(libraryCatalogSyncedProvider.future);
    expect(device.read(hasWholeLibraryProvider), isTrue);
  });
}
