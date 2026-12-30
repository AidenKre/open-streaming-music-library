import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/widgets/library_sync_status_view.dart';

import '../fake_session_controls.dart';

void main() {
  testWidgets('listens restored from a backup are said, and Reset… asks with '
      'what will be lost before it resets', (tester) async {
    final session = FakeSessionControls()
      ..lossSummaries = const ['2 lost listens'];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          syncLineProvider.overrideWithValue(const ListensRestoredLine()),
          sessionControlsProvider.overrideWithValue(session),
        ],
        child: const MaterialApp(home: Scaffold(body: LibrarySyncStatusView())),
      ),
    );
    expect(
      find.text(
        "The server's listening history looks restored from an older backup. "
        "This device can't load new listens from it until it is reset.",
      ),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsNothing);

    await tester.tap(find.text('Reset…'));
    await tester.pumpAndSettle();
    expect(find.text('These will be lost:\n2 lost listens'), findsOneWidget);
    expect(session.calls, isEmpty);
    await tester.tap(find.text('Reset and disconnect'));
    await tester.pumpAndSettle();
    expect(session.calls, ['disconnect']);
  });
}
