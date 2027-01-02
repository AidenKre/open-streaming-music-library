import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/services/history/history_diagnostics.dart';

import '../../../helpers/close_top_page.dart';
import '../../../helpers/queued_toasts.dart';
import '../sync_storage_harness.dart';

/// What the commands of the page Sync & storage do.
void main() {
  _detailsTests();
  _retryTests();
  _keepTests();
  _leftPageTests();
  _downloadedTests();
}

HistoryEventPayload _event(String uuid) => HistoryEventPayload(
  eventUuid: uuid,
  kind: 'play',
  entityType: 'track',
  entityRef: 'track-abc',
  occurredAt: 1000,
);

HistoryDiagnostics _conflicts(List<(String, int)> events) => HistoryDiagnostics(
  conflicts: [
    for (final (uuid, revision) in events)
      (
        local: _event(uuid),
        server: HistoryServerEvent(
          payload: _event(uuid),
          revision: revision,
          receivedAt: 7,
        ),
      ),
  ],
);

void _detailsTests() {
  test('each part opens and closes by itself, and stays as it is when what it '
      'says changes', () async {
    final page = await SyncStorageHarness.open();
    page.cleanup = 1;
    List<SyncPart> open() => [
      for (final part in page.state.parts)
        if (part.isOpen) part.part,
    ];
    expect(open(), isEmpty);

    page.commands.toggleDetails(.cleanup);
    page.commands.toggleDetails(.signIn);
    expect(open(), [SyncPart.signIn, SyncPart.cleanup]);

    page.cleanup = 2;
    expect(open(), [SyncPart.signIn, SyncPart.cleanup]);

    page.commands.toggleDetails(.signIn);
    expect(open(), [SyncPart.cleanup]);
  });

  test('a part stays open while the page is open and not drawn, also when what '
      'it says changes, and is closed when the page is opened anew', () async {
    final page = await SyncStorageHarness.open();
    page.cleanup = 1;
    final navigation = page.container.read(navigationCommandsProvider)
      ..open(const OpenSyncDiagnostics());
    page.commands.toggleDetails(.cleanup);

    navigation.selectTab(.search);
    await page.leave();
    page.cleanup = 2;
    await page.container.pump();
    page.draw();
    await pumpEventQueue();
    expect(page.part(.cleanup).isOpen, isTrue);
    expect(page.part(.cleanup).summary, ['Storage cleanup pending (2)']);

    await page.leave();
    navigation.selectTab(.home);
    closeTopPage(page.container);
    await page.container.pump();
    page.draw();
    expect(page.part(.cleanup).isOpen, isFalse);
  });
}

void _retryTests() {
  test('Retry asks the history service once for each press', () async {
    final page = await SyncStorageHarness.open();
    page.commands.retryHistory();
    await pumpEventQueue();
    expect(page.historyActions.calls, ['retry']);
    page.commands.retryHistory();
    await pumpEventQueue();
    expect(page.historyActions.calls, ['retry', 'retry']);
    expect(queuedToasts(page.container), isEmpty);
    expect(page.failures.lines, isEmpty);
  });

  test('a Retry that cannot be made says so', () async {
    final page = await SyncStorageHarness.open();
    page.historyActions.error = StateError('disk full');
    page.commands.retryHistory();
    await pumpEventQueue();
    expect(
      [for (final toast in queuedToasts(page.container)) toast.message],
      ["Couldn't retry the history sync."],
    );
    expect(page.failures.lines, [
      "Couldn't retry the history sync. StateError",
    ]);
  });
}

void _keepTests() {
  test("the server's copy is kept only after the question, once, and for the "
      'conflict that was pressed', () async {
    final page = await SyncStorageHarness.open();
    page.history = _conflicts([('first', 3), ('second', 5)]);
    page.commands.keepServerVersion('second');

    final question = page.question!;
    expect(question.title, "Keep the server's version?");
    expect(
      question.body,
      "This device's copy of the event is replaced with the server's.",
    );
    expect(question.confirmLabel, "Keep the server's version");
    expect(page.historyActions.calls, isEmpty);

    page.prompts.confirm(question);
    await pumpEventQueue();
    expect(page.historyActions.calls, ['keep second@5']);
  });

  test('Cancel on the question changes nothing, and a conflict that is gone '
      'is not asked about', () async {
    final page = await SyncStorageHarness.open();
    page.history = _conflicts([('first', 3)]);
    page.commands.keepServerVersion('first');
    page.prompts.cancel(page.question!);
    await pumpEventQueue();
    expect(page.historyActions.calls, isEmpty);
    expect(page.part(.history).details!.conflicts, hasLength(1));

    page.history = _conflicts([]);
    page.commands.keepServerVersion('first');
    expect(page.question, isNull);
  });

  test("a server's copy that cannot be kept says so", () async {
    final page = await SyncStorageHarness.open();
    page.history = _conflicts([('first', 3)]);
    page.historyActions.error = StateError('disk full');
    page.commands.keepServerVersion('first');
    page.prompts.confirm(page.question!);
    await pumpEventQueue();
    expect(
      [for (final toast in queuedToasts(page.container)) toast.message],
      ["Couldn't keep the server's version."],
    );
    expect(page.failures.lines, [
      "Couldn't keep the server's version. StateError",
    ]);
  });
}

void _leftPageTests() {
  group('keeping the server version from a page that has gone', () {
    test('a failure is told and logged when the question is answered after '
        'the page was closed', () async {
      final page = await SyncStorageHarness.open();
      page.history = _conflicts([('first', 3)]);
      page.historyActions.error = StateError('disk full');
      page.commands.keepServerVersion('first');
      final question = page.question!;

      await page.leave();
      page.prompts.confirm(question);
      await pumpEventQueue();

      expect(page.historyActions.calls, ['keep first@3']);
      expect(
        [for (final toast in queuedToasts(page.container)) toast.message],
        ["Couldn't keep the server's version."],
      );
      expect(page.failures.lines, [
        "Couldn't keep the server's version. StateError",
      ]);
    });
  });
}

void _downloadedTests() {
  test('Open Downloaded opens the library with only its downloads', () async {
    final page = await SyncStorageHarness.open();
    page.commands.openDownloaded();
    expect(page.destinations, const [OpenLibrary(downloadedOnly: true)]);
  });
}
