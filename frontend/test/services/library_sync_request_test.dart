// The library sync that the user asks for, from the press to its end.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_sync_request.dart';

import '../helpers/library_sync_container.dart';
import '../helpers/stub_track_sync.dart';
import '../helpers/test_offline.dart';

const _refused = SyncRefusedLine('The music folder on the server is gone.');

class _Rig {
  _Rig._(this._container, this.sync, this.offline) {
    open();
  }

  static Future<_Rig> create([SyncLine line = const NoSyncLine()]) async {
    final (container, sync, offline) = await librarySyncContainer(
      TrackSyncState(library: line),
    );
    return _Rig._(container, sync, offline);
  }

  final ProviderContainer _container;
  final RecordingTrackSync sync;
  final TestOffline offline;
  late ProviderSubscription<SyncLine> _view;

  SyncLine get line => _view.read();

  /// The page that shows the line opens.
  void open() =>
      _view = _container.listen(librarySyncRequestProvider, (_, _) {});

  /// It closes, and what only it needed ends.
  Future<void> close() {
    _view.close();
    return _container.pump();
  }

  Future<void> press() =>
      _container.read(librarySyncRequestProvider.notifier).syncNow();

  /// What the sync itself tells everybody.
  void tell(SyncLine line) => sync.set(TrackSyncState(library: line));
}

void main() {
  _pressTests();
  _endTests();
  _offTests();
  _restoredListensTests();
}

void _pressTests() {
  test('it syncs from the press on, and a second press starts nothing until '
      'the end', () async {
    final rig = await _Rig.create();
    expect(rig.line, const NoSyncLine());

    final pressed = rig.press();
    // The connection is still being checked: the sync says nothing yet.
    expect(rig.line, const SyncingLine());
    await rig.press();
    rig.tell(const SyncingLine());
    await rig.press();
    rig.tell(const NoSyncLine());
    expect(rig.line, const SyncingLine());
    expect(rig.sync.userSyncs, hasLength(1));

    rig.sync.userSyncs.single.complete(const NoSyncLine());
    await pressed;
    expect(rig.line, const NoSyncLine());
  });

  test('it still syncs when the page is closed and opened again before the '
      'sync begins', () async {
    final rig = await _Rig.create();
    final pressed = rig.press();
    expect(rig.line, const SyncingLine());
    await rig.close();

    rig.open();
    expect(rig.line, const SyncingLine());
    await rig.press();
    expect(rig.sync.userSyncs, hasLength(1));

    rig.sync.userSyncs.single.complete(const NoSyncLine());
    await pressed;
    expect(rig.line, const NoSyncLine());
  });

  test('while another sync runs a press starts nothing', () async {
    final rig = await _Rig.create(const SyncingLine());
    await rig.press();
    expect(rig.line, const SyncingLine());
    expect(rig.sync.userSyncs, isEmpty);
  });
}

void _endTests() {
  for (final end in const [SyncFailedLine(), _refused]) {
    test('after ${end.runtimeType} it says so, can be pressed again, and '
        'leaves nothing after a good end', () async {
      final rig = await _Rig.create();
      final pressed = rig.press();
      rig.tell(end);
      rig.sync.userSyncs.single.complete(end);
      await pressed;
      expect(rig.line, end);

      final again = rig.press();
      expect(rig.line, const SyncingLine());
      rig.tell(const NoSyncLine());
      rig.sync.userSyncs.last.complete(const NoSyncLine());
      await again;
      expect(rig.sync.userSyncs, hasLength(2));
      expect(rig.line, const NoSyncLine());
    });
  }

  for (final (how, complete) in [
    ('without a sync', (RecordingTrackSync s) => s.userSyncs[0].complete()),
    (
      'with an error',
      (RecordingTrackSync s) =>
          s.userSyncs[0].completeError(StateError('no database')),
    ),
  ]) {
    test('a request that ends $how has failed, until any sync runs', () async {
      final rig = await _Rig.create();
      final pressed = rig.press();
      complete(rig.sync);
      await pressed;
      expect(rig.line, const SyncFailedLine());

      rig.tell(const SyncingLine());
      expect(rig.line, const SyncingLine());
      rig.tell(const NoSyncLine());
      expect(rig.line, const NoSyncLine());
    });
  }
}

void _offTests() {
  test('with a restored server a press starts nothing', () async {
    final rig = await _Rig.create(const ServerRestoredLine());
    await rig.press();
    expect(rig.line, const ServerRestoredLine());
    expect(rig.sync.userSyncs, isEmpty);
  });

  test('offline a press starts nothing, and a request that ends there has '
      'not failed', () async {
    final rig = await _Rig.create();
    final pressed = rig.press();
    rig.offline.set(true);
    expect(rig.line, const NoSyncLine());

    rig.sync.userSyncs.single.complete(null);
    await pressed;
    await rig.press();
    expect(rig.sync.userSyncs, hasLength(1));

    rig.offline.set(false);
    expect(rig.line, const NoSyncLine());
  });
}

void _restoredListensTests() {
  test('while the listens on the server are those of a backup, the library '
      'still syncs on a press and says when it could not', () async {
    final rig = await _Rig.create(const ListensRestoredLine());
    expect(rig.line, const ListensRestoredLine());

    final pressed = rig.press();
    expect(rig.line, const SyncingLine());
    rig.sync.userSyncs.single.complete(null);
    await pressed;
    expect(rig.line, const SyncFailedLine());
  });
}
