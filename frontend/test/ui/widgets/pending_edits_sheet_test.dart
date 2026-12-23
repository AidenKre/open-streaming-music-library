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
      conflicts: const [EditIssue(uuidId: 'u1', trackName: 'Naima')],
    );
    expect(
      tester.getTopLeft(find.text(sentences.first)).dy,
      greaterThan(tester.getTopLeft(find.text('Naima')).dy),
    );
    await teardownTree(tester);
  });
}

void main() {
  _waitingTests();
}
