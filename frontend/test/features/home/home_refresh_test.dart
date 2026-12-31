import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/services/track_sync.dart';

import '../../helpers/short_timers.dart';
import 'home_harness.dart';

void main() {
  _visibleTests();
  _refreshTests();
}

void _visibleTests() {
  group('Home shows', () {
    test(
      'each time Home shows, one snapshot is taken and Suggestions is told, '
      'without a sync',
      withoutShortWaits(() async {
        final h = await HomeHarness.create();
        h.commands
          ..setHomeVisible(true)
          ..setHomeVisible(true);
        expect(h.played.calls, ['take snapshot']);
        h.commands.setHomeVisible(false);
        expect(h.played.calls, ['take snapshot']);
        h.commands.setHomeVisible(true);
        expect(h.played.calls, ['take snapshot', 'take snapshot']);
        expect(h.suggested.calls, [
          'home visible true',
          'home visible false',
          'home visible true',
        ]);
        expect(h.added.calls, isEmpty);
        expect(h.sync.userSyncs, isEmpty);
        expect(h.sync.syncs + h.sync.freshSyncs, 0);
      }),
    );
  });
}

void _refreshTests() {
  group('the refresh button', () {
    test(
      'refresh runs one sync, then takes a snapshot and new picks, also after '
      'a failed sync',
      withoutShortWaits(() async {
        final h = await HomeHarness.create();
        h.commands
          ..pressRefresh()
          ..pressRefresh();
        expect(h.sync.userSyncs, hasLength(1));
        expect(h.refreshed, isEmpty);
        h.sync.userSyncs.single.complete(const NoSyncLine());
        await h.reaches(h.refreshed, 2);
        expect(h.refreshed, ['snapshot', 'new picks']);
        h.commands.pressRefresh();
        expect(h.sync.userSyncs, hasLength(2));
        h.sync.set(const TrackSyncState(library: SyncFailedLine()));
        h.sync.userSyncs.last.complete(const SyncFailedLine());
        await h.reaches(h.refreshed, 4);
        expect(h.refreshed.sublist(2), ['snapshot', 'new picks']);
        await h.shows((state) => state.syncLine == const SyncFailedLine());
        expect(h.state.status, const ReadyStatus());
      }),
    );

    test(
      'offline the refresh is off',
      withoutShortWaits(() async {
        final h = await HomeHarness.create(offline: true);
        expect(h.state.canRefresh, isFalse);
        h.commands.pressRefresh();
        expect(h.sync.userSyncs, isEmpty);
        expect(h.refreshed, isEmpty);
      }),
    );
  });
}
