// "All uploaded" is about every listen of this device; the number of listens
// said to be included is about the chosen period.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/listening_sync_note.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';
import '../../helpers/test_zones.dart';

final _now = DateTime.utc(2026, 12, 20, 12);

HistoryEventPayload _event(String uuid, String kind, DateTime at) =>
    HistoryEventPayload(
      eventUuid: uuid,
      kind: kind,
      entityType: 'track',
      entityRef: 't-1',
      occurredAt: at.millisecondsSinceEpoch,
      secondsPlayed: kind == HistoryKind.play ? 30.5 : null,
    );

void main() {
  test('a listen from 14 days ago that waits is not in the last 7 days, and '
      'not all listens are uploaded until it is', () async {
    SharedPreferences.setMockInitialValues({});
    final db = testDatabase();
    final token = await seedTestBinding(db);
    final container = testContainer(
      db: db,
      overrides: [
        autoVerifiedGateOverride(),
        zoneOffsetProvider.overrideWithValue(fixedZone(Duration.zero)),
      ],
    );
    final history = container.read(historyRepositoryProvider);
    final old = _event(
      'old',
      HistoryKind.play,
      _now.subtract(const Duration(days: 14)),
    );
    await history.insertLocal(token, old);
    // A click is no listen, so it may go on waiting.
    await history.insertLocal(token, _event('click', 'clicked', _now));

    Future<ListeningSyncNote> note() async => ListeningSyncNote.of(
      diagnostics: await container.read(historyDiagnosticsProvider.future),
      pendingListens: await container
          .read(listeningStatsRepositoryProvider)
          .pendingListens(
            LocalWeekRange(_now, firstWeekday: DateTime.monday),
            1000,
            _now.millisecondsSinceEpoch,
          ),
    );

    container.listen(historyDiagnosticsProvider, (_, _) {});
    final waiting = await note();
    expect(waiting.pendingListens, 0);
    expect(waiting.allUploaded, isFalse);

    await HistoryRepository(db).applyAck(token, ['old'], ['old']);
    while (container.read(historyDiagnosticsProvider).value!.pendingListens >
        0) {
      await pumpEventQueue();
    }
    expect((await note()).allUploaded, isTrue);
  });
}
