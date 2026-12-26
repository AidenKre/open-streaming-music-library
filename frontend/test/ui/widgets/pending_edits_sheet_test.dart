import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/ui/edit_controller.dart';
import 'package:frontend/ui/widgets/pending_edits_banner.dart';

import '../../helpers/pump_app.dart';

/// Opens the sheet over these edits.
Future<void> _openSheet(
  WidgetTester tester, {
  List<String> waitingFor = const [],
  List<EditIssue> conflicts = const [],
  List<EditIssue> held = const [],
  EditControls? controls,
}) async {
  await pumpApp(
    tester,
    Builder(
      builder: (context) => TextButton(
        onPressed: () => showEditIssues(context),
        child: const Text('Open'),
      ),
    ),
    scaffold: true,
    overrides: [
      conflictedEditIssuesProvider.overrideWith((ref) => conflicts),
      rejectedEditIssuesProvider.overrideWith((ref) => const []),
      waitingEditSentencesProvider.overrideWith(
        (ref) => Stream.value(waitingFor),
      ),
      waitingEditIssuesProvider.overrideWith((ref) => held),
      if (controls != null) editControlsProvider.overrideWithValue(controls),
    ],
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

void _waitingTests() {
  const sentences = ['The disk is full.', 'The music folder is read-only.'];

  testWidgets('the sheet lists what waiting edits wait for, without a '
      'conflict or a rejection', (tester) async {
    await _openSheet(tester, waitingFor: sentences);
    for (final sentence in sentences) {
      expect(find.text(sentence), findsOneWidget);
    }
    expect(find.text('Nothing to review'), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('the sheet lists it below the conflicts', (tester) async {
    await _openSheet(
      tester,
      waitingFor: sentences,
      conflicts: const [EditIssue(entryId: 1, name: 'Naima')],
    );
    expect(
      tester.getTopLeft(find.text(sentences.first)).dy,
      greaterThan(tester.getTopLeft(find.text('Naima')).dy),
    );
    await teardownTree(tester);
  });
}

class _GivenUp extends Fake implements EditControls {
  final ids = <int>[];

  @override
  Future<void> giveUpWaiting(int entryId) async => ids.add(entryId);
}

void _heldTests() {
  testWidgets('a waiting edit of one track is listed by name with its reason, '
      'which is not listed twice, and can be given up', (tester) async {
    final controls = _GivenUp();
    await _openSheet(
      tester,
      waitingFor: const ['The disk is full.', 'Check at next start.'],
      held: const [
        EditIssue(
          entryId: 7,
          name: 'Naima',
          rejectionReason: 'Check at next start.',
        ),
      ],
      controls: controls,
    );

    expect(find.widgetWithText(ListTile, 'Naima'), findsOneWidget);
    expect(find.text('Check at next start.'), findsOneWidget);
    expect(find.text('The disk is full.'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Take server'));
    expect(controls.ids, [7]);
    await teardownTree(tester);
  });
}

void main() {
  _waitingTests();
  _heldTests();
}
