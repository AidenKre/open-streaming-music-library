import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/history_api.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/history_sync_service.dart';

import '../../helpers/no_server_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

void main() {
  test("a conflict is over once the server's version was kept, before the next "
      'pull', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db);
    final repository = HistoryRepository(db);
    await repository.insertLocal(token, _listenOf(30));
    final service = _OfflineService(repository, SyncCursorStore(db));
    addTearDown(service.status.dispose);
    final container = testContainer(
      db: db,
      overrides: [
        historyRepositoryProvider.overrideWithValue(repository),
        historySyncServiceProvider.overrideWithValue(service),
      ],
    )..listen(historyDiagnosticsProvider, (_, _) {});
    Future<HistoryDiagnostics> read() async {
      await pumpEventQueue();
      return container.read(historyDiagnosticsProvider).requireValue;
    }

    final server = HistoryServerEvent(
      payload: _listenOf(99),
      revision: 5,
      receivedAt: 7,
    );
    service.status.value = HistorySyncStatus(blockedConflicts: [server]);
    expect((await read()).conflicts, hasLength(1));

    await repository.keepServerVersion(token, server);
    expect((await read()).conflicts, isEmpty);
    expect((await read()).summary(isOffline: false), 'Up to date');
  });
}

HistoryEventPayload _listenOf(double seconds) => HistoryEventPayload(
  eventUuid: 'mine',
  kind: 'play',
  entityType: 'track',
  entityRef: 't-1',
  occurredAt: 1000,
  secondsPlayed: seconds,
);

/// Has the status that a test gives it, and never pulls.
class _OfflineService extends HistorySyncService {
  _OfflineService(HistoryRepository repository, SyncCursorStore cursors)
    : super(
        repository: repository,
        api: HistoryApi(api: noServerApi()),
        cursors: cursors,
        verifiedToken: () => null,
        isOffline: () => true,
        supportsHistory: () async => false,
      );

  @override
  final ValueNotifier<HistorySyncStatus> status = ValueNotifier(
    const HistorySyncStatus(),
  );
}
