import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart' show ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/select_bar.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/text_field.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/text_fields.dart' show typeIn;
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'manage_library_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _deletionTests();
  _pickTests();
  _toolTests();
  _listTests();
}

const _widths = [390.0, 1280.0];

/// What the state says while no track can be deleted, and whether asking the
/// server once more can help.
const _unavailable = [
  (text: 'Checking what this server allows…', canCheckAgain: false),
  (text: "This server doesn't offer library tools.", canCheckAgain: true),
  (text: turnedOffText, canCheckAgain: true),
  (
    text:
        "Can't reach the server right now. Server deletion needs a "
        'connection.',
    canCheckAgain: false,
  ),
  (
    text: 'Server deletion is not available: you are signed out.',
    canCheckAgain: false,
  ),
];

bool _isEnabled(WidgetTester tester, String label) =>
    spokenNode(label).getSemanticsData().flagsCollection.isEnabled ==
    Tristate.isTrue;

void _deletionTests() => group('deletion', () {
  for (final width in _widths) {
    testWidgets('that is being checked, not offered, turned off, without a '
        'connection or blocked is told in its sentence, and Review deletion is '
        'off while the history still opens, at $width', (tester) async {
      for (final (:text, :canCheckAgain) in _unavailable) {
        final commands = await showManage(
          tester,
          manageState(
            picked: approvedPicks,
            deletionText: text,
            canCheckAgain: canCheckAgain,
          ),
          width: width,
        );
        expect(find.text(text), findsWidgets, reason: text);
        expect(_isEnabled(tester, 'Review deletion'), isFalse, reason: text);

        await tester.tap(buttonNamed('Review deletion'), warnIfMissed: false);
        await tester.tap(buttonNamed('Deletion history'));
        expect(buttonNamed('Check again'), findsExactly(canCheckAgain ? 1 : 0));
        if (canCheckAgain) await tester.tap(buttonNamed('Check again'));
        expect(commands.calls, [
          'deletions',
          if (canCheckAgain) 'check again',
        ], reason: text);

        // Without a pick there is no button to be off, but still the sentence.
        await showManage(
          tester,
          manageState(deletionText: text, canCheckAgain: canCheckAgain),
          width: width,
        );
        expect(find.byType(SelectBar), findsNothing);
        expect(find.text(text), findsOneWidget, reason: text);
      }
    });
  }
});

void _pickTests() => group('picked tracks', () {
  for (final width in _widths) {
    testWidgets('are counted with their length and size, and can be reviewed '
        'or cleared, at $width', (tester) async {
      final commands = await showManage(tester, approvedManage, width: width);
      expect(find.text(readyText), findsOneWidget);
      expect(
        typedIn(tester, find.byType(SelectBar)),
        allOf(
          contains('3selected'),
          contains(width < 600 ? '10:33·76MB' : '10:33·76MBontheserver'),
        ),
      );
      await tester.tap(buttonNamed('Review deletion'));
      await tester.tap(buttonNamed('Clear'));
      expect(commands.calls, ['review deletion', 'clear selection']);
    });
  }

  testWidgets('leave out a length or a size that is not known', (tester) async {
    Future<String> bar({Duration? length, int? bytes}) async {
      await showManage(
        tester,
        manageState(
          picked: approvedPicks,
          pickedLength: length,
          pickedBytes: bytes,
        ),
        width: 1280,
      );
      return typedIn(tester, find.byType(SelectBar));
    }

    expect(
      await bar(length: const Duration(minutes: 10, seconds: 33)),
      allOf(contains('3selected10:33'), isNot(contains('MB'))),
    );
    expect(await bar(bytes: 75960000), contains('3selected76MBontheserver'));
    final neither = await bar();
    expect(neither, contains('3selected'));
    expect(neither, isNot(contains('ontheserver')));
  });
});

void _toolTests() => group('the tools', () {
  for (final width in _widths) {
    testWidgets('order and search the list, at $width', (tester) async {
      final commands = await showManage(tester, manageState(), width: width);
      await tester.tap(buttonNamed('Sort: Title'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Album').hitTestable());
      await tester.pumpAndSettle();
      expect(commands.calls, ['sort album']);
      commands.calls.clear();

      final field = find.byType(TextField);
      await tester.tap(field);
      await tester.pump();
      await typeIn(tester, field, 'salt');
      await tester.testTextInput.receiveAction(.search);
      expect(commands.calls, [
        'change search text salt',
        'submit search text salt',
      ]);
    });
  }

  testWidgets('keep the longest order on one line, on a phone with the history '
      'below it', (tester) async {
    for (final (width, isBeside) in [(390.0, false), (1280.0, true)]) {
      await showManage(tester, manageState(sort: .dateAdded), width: width);
      final order = buttonNamed('Recently added');
      final history = buttonNamed('Deletion history');
      final label = find.descendant(
        of: order,
        matching: find.text('Recently added'),
      );
      expect(tester.getSize(label).height, lessThan(30), reason: '$width');
      expect(
        tester.getTopLeft(history).dy < tester.getBottomLeft(order).dy,
        isBeside,
        reason: '$width',
      );
    }
  });
});

/// The spoken text of the row called [title].
String _spokenRow(WidgetTester tester, String title) =>
    spokenLabels(tester).singleWhere((it) => it.startsWith('$title, '));

void _listTests() => group('the list', () {
  for (final width in _widths) {
    testWidgets('picks the track that is tapped, and says its names, the size '
        'on the server and the length, at $width', (tester) async {
      final commands = await showManage(
        tester,
        manageState(
          rows: [
            managedRow('z', 'Alder'),
            managedRow(
              'm',
              'Birch',
              isPlaying: true,
              download: const DownloadSaved(quality: '192 kbps'),
            ),
            managedRow('a', 'Cedar', bytes: null, length: null),
          ],
          picked: const {'m'},
        ),
        width: width,
      );
      expect(
        _spokenRow(tester, 'Alder'),
        'Alder, Mira Velde, Salt and Signal, 24 MB, 3:21',
      );
      expect(_spokenRow(tester, 'Cedar'), 'Cedar, Mira Velde, Salt and Signal');
      expect(
        [
          for (final row in tester.widgetList<TrackRow>(find.byType(TrackRow)))
            (row.id, row.tickBox!.isTicked),
        ],
        [('z', false), ('m', true), ('a', false)],
      );
      // No row says how its download stands.
      expect(find.textContaining('Downloaded'), findsNothing);
      expect(find.textContaining('Saved'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('manage.row.a')));
      await tester.tap(find.byKey(const ValueKey('manage.row.z')));
      expect(commands.calls, ['tap a', 'tap z']);
    });
  }

  testWidgets('asks for more once near its end, and not where no more may '
      'follow', (tester) async {
    final rows = [for (var i = 0; i < 60; i++) managedRow('$i', 'Track $i')];
    Future<List<String>> callsAt(double offset, LoadStatus more) async {
      final commands = await showManage(
        tester,
        manageState(rows: rows, moreStatus: more),
        width: 390,
        height: 844,
      );
      if (offset > 0) {
        await tester.dragFrom(const Offset(200, 700), Offset(0, -offset));
      }
      await tester.pump();
      return commands.calls;
    }

    expect(await callsAt(0, const LoadingStatus()), isEmpty);
    expect(await callsAt(2400, const LoadingStatus()), ['load more']);
    expect(await callsAt(2400, const ReadyStatus()), isEmpty);
  });

  testWidgets('that failed is read again, as a whole or from its last row', (
    tester,
  ) async {
    const failed = ErrorStatus(message: 'It broke.', canRetry: true);
    for (final state in [
      manageState(status: failed),
      manageState(rows: [managedRow('a', 'Alder')], moreStatus: failed),
    ]) {
      final commands = await showManage(tester, state, width: 390);
      expect(find.text('It broke.'), findsOneWidget);
      await tester.tap(buttonNamed('Try again'));
      expect(commands.calls, ['try again']);
    }
  });
});
