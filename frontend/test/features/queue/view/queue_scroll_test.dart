import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/display.dart';

import 'queue_stage.dart';

void main() {
  _openingTests();
  _newQueueTests();
  _reportTests();
  _toTopTests();
  _loadTests();
  _movingTests();
  _playerTests();
}

/// Thirty rows that have played, the current one and sixty to come, all of its
/// source, with the row at [index] scrolled [offset] past its top.
QueueState _long(
  int index,
  double offset, {
  LoadStatus beforeStatus = const ReadyStatus(),
  LoadStatus afterStatus = const ReadyStatus(),
}) => queueWith(
  played: 30,
  added: 0,
  source: 60,
  place: QueuePlace(index, offset),
  beforeStatus: beforeStatus,
  afterStatus: afterStatus,
);

void _openingTests() {
  // Row 31 has a heading above it, which is no part of its place.
  for (final index in [33, 31]) {
    testWidgets('the first frame has row $index of the place at its offset, '
        'whatever the frame has kept', (tester) async {
      final stage = QueueStage(tester, _long(index, 12));
      await stage.show(startOffset: 200);
      expect(stage.topOf('Song $index'), closeTo(-12, 0.1));
    });
  }

  testWidgets('words above the rows do not move the place', (tester) async {
    final stage = QueueStage(
      tester,
      _long(
        33,
        12,
        beforeStatus: const ErrorStatus(
          message: queueRowsFailedMessage,
          canRetry: true,
        ),
      ),
    );
    await stage.show();
    expect(stage.topOf('Song 33'), closeTo(-12, 0.1));
  });

  testWidgets('a place near the end shows the end', (tester) async {
    final stage = QueueStage(tester, _long(88, 0));
    await stage.show();
    expect(stage.scroll.pixels, stage.scroll.maxScrollExtent);
    expect(stage.topOf('Song 90'), closeTo(844 - 50, 0.1));
  });

  testWidgets('a place stands below the status bar, and the end above the home '
      'indicator', (tester) async {
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    for (final (index, title, top) in const [
      (33, 'Song 33', 47.0 - 12),
      (88, 'Song 90', 844.0 - 34 - 50),
    ]) {
      final stage = QueueStage(tester, _long(index, 12));
      await stage.show();
      expect(stage.topOf(title), closeTo(top, 0.1), reason: title);
    }
  });

  testWidgets('a queue that begins with the current track opens with its '
      'title, and at the row where the page was scrolled before', (
    tester,
  ) async {
    final stage = QueueStage(tester, queueWith(source: 40));
    await stage.show();
    expect(stage.scroll.pixels, 0);
    final atTop = stage.topOf('Song 1');

    await stage.show(startOffset: 300);
    expect(stage.scroll.pixels, greaterThan(0));
    expect(stage.topOf('Song 1'), lessThan(atTop));
  });

  testWidgets('another queue that begins with its current track is shown from '
      'the title', (tester) async {
    final stage = QueueStage(tester, _long(33, 12));
    await stage.show();
    stage.hand(
      queueOf(
        [
          for (var index = 200; index < 240; index++)
            queueRow(index, current: 200),
        ],
        place: const QueuePlace(0, 0),
        queueId: 2,
      ),
    );
    await tester.pump();
    expect(stage.scroll.pixels, 0);
  });
}

/// The queue [id] as a new album starts it: at its first track.
QueueState _album(int id) => queueWith(added: 0, source: 40, queueId: id);

void _newQueueTests() {
  testWidgets('a tab that was left far down opens at its title and count for '
      'another queue, and keeps its place for the same one', (tester) async {
    final stage = QueueStage(tester, _album(8));
    final told = <Object?>[];
    await stage.show(startOffset: 900, startQueueId: 7, onListValue: told.add);
    expect(stage.scroll.pixels, 0);
    expect(find.byType(Display).hitTestable(), findsOneWidget);
    expect(find.textContaining('40 tracks').hitTestable(), findsOneWidget);
    expect(told.last, 8);

    await stage.show(startOffset: 900, startQueueId: 8);
    expect(stage.scroll.pixels, greaterThan(0));
  });
}

void _reportTests() {
  testWidgets('it tells the first and the last row on screen once it is drawn '
      'and as it scrolls', (tester) async {
    final stage = QueueStage(tester, _long(33, 12));
    await stage.show();
    // 844 pixels from 12 pixels into row 33, of 50 pixels a row.
    final (:entryId, :offset, :lastEntryId) = stage.commands.reports.last;
    expect((entryId, lastEntryId), (entryAt(33), entryAt(50)));
    expect(offset, closeTo(12, 0.1));

    stage.scroll.jumpTo(stage.scroll.pixels + 60);
    final after = stage.commands.reports.last;
    expect((after.entryId, after.lastEntryId), (entryAt(34), entryAt(51)));
    expect(after.offset, closeTo(22, 0.1));
  });

  testWidgets('a move to a place is reported once, and moves nothing again', (
    tester,
  ) async {
    final stage = QueueStage(tester, _long(33, 12));
    await stage.show();
    await tester.pump();
    stage.commands.reports.clear();

    stage.hand(_long(50, 7));
    await tester.pump();
    expect(stage.topOf('Song 50'), closeTo(-7, 0.1));
    final reports = [...stage.commands.reports];
    expect(reports, hasLength(1));
    expect(reports.single.entryId, entryAt(50));

    await tester.pump();
    await tester.pump();
    expect(stage.commands.reports, reports);
    expect(stage.topOf('Song 50'), closeTo(-7, 0.1));
  });
}

void _toTopTests() {
  testWidgets('a press on its own tab shows the top, tells the first row and '
      'asks for the rows before it', (tester) async {
    final stage = QueueStage(
      tester,
      _long(33, 12, beforeStatus: const LoadingStatus()),
    );
    await stage.show();
    expect(stage.commands.calls, isNot(contains('load before')));

    stage.pressShownTab();
    await tester.pumpAndSettle();
    expect(stage.scroll.pixels, 0);
    expect(stage.commands.reports.last.entryId, entryAt(0));
    expect(stage.commands.calls, contains('load before'));
  });
}

void _loadTests() {
  for (final (index, calls) in const [
    (3, ['load before']),
    (45, <String>[]),
    (75, ['load after']),
  ]) {
    testWidgets('at row $index of 91 it asks for $calls', (tester) async {
      final stage = QueueStage(
        tester,
        _long(
          index,
          0,
          beforeStatus: const LoadingStatus(),
          afterStatus: const LoadingStatus(),
        ),
      );
      await stage.show();
      expect(stage.commands.calls.toSet(), calls.toSet());
    });
  }

  testWidgets('at an end of the queue, and after a failure, it asks for '
      'nothing', (tester) async {
    const failed = ErrorStatus(message: queueRowsFailedMessage, canRetry: true);
    for (final (index, before, after) in const [
      (3, ReadyStatus(), LoadingStatus()),
      (3, failed, LoadingStatus()),
      (75, LoadingStatus(), ReadyStatus()),
      (75, LoadingStatus(), failed),
    ]) {
      final stage = QueueStage(
        tester,
        _long(index, 0, beforeStatus: before, afterStatus: after),
      );
      await stage.show();
      expect(stage.commands.calls, isEmpty, reason: '$index $before $after');
      expect(stage.commands.reports, isNotEmpty);
    }
  });
}

/// The queue of [_long] with five more rows above all of it, standing where
/// [stage] last said.
QueueState _withFiveAbove(QueueStage stage) {
  final report = stage.commands.reports.last;
  final before = _long(0, 0);
  final index = before.rows.indexWhere((it) => it.entryId == report.entryId);
  return queueOf(
    [for (var i = -5; i < 0; i++) queueRow(i, current: 30), ...before.rows],
    place: QueuePlace(index + 5, report.offset),
    headings: [
      for (final heading in before.headings)
        QueueHeading(heading.text, index: heading.index + 5),
    ],
  );
}

void _movingTests() {
  testWidgets('rows that come while a finger moves the list leave it under the '
      'finger', (tester) async {
    final stage = QueueStage(tester, _long(45, 12));
    await stage.show();
    final finger = await tester.startGesture(const Offset(180, 600));
    await finger.moveBy(const Offset(0, -40));
    await tester.pump();
    final before = stage.topOf('Song 48');

    stage.hand(_withFiveAbove(stage));
    // The finger moves on before the rows are drawn.
    await finger.moveBy(const Offset(0, -10));
    await tester.pump();
    expect(stage.topOf('Song 48'), closeTo(before - 10, 0.1));
    await finger.moveBy(const Offset(0, -10));
    await tester.pump();
    expect(stage.topOf('Song 48'), closeTo(before - 20, 0.1));
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('rows that come during a fling do not stop it, nor does the list '
      'jump', (tester) async {
    final stage = QueueStage(tester, _long(35, 12));
    await stage.show();
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, -200),
      900,
    );
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    final before = stage.topOf('Song 48');

    stage.hand(_withFiveAbove(stage));
    await tester.pump();
    expect(stage.topOf('Song 48'), closeTo(before, 0.1));
    var last = before;
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final top = stage.topOf('Song 48');
      expect(top, inExclusiveRange(last - 40, last), reason: 'frame $frame');
      last = top;
    }
    await tester.pumpAndSettle();
  });
}

void _playerTests() {
  testWidgets('the player is left where it is until its place is known, and '
      'what stands above the list does not move with it', (tester) async {
    QueueState from(int first, {QueuePlace? place}) => queueOf([
      for (var index = first; index < 30; index++)
        queueRow(index, current: first - 1),
    ], place: place);
    final stage = QueueStage(tester, from(1), placement: .player);
    await stage.show(above: 500);
    stage.scroll.jumpTo(80);
    await tester.pump();
    expect(stage.scroll.pixels, 80);
    final top = stage.topOf('Song 1');
    final (:entryId, :offset, lastEntryId: _) = stage.commands.reports.last;
    expect(entryId, entryAt(1));
    expect(offset, closeTo(-top, 0.1));

    // The next track begins, and its row leaves the list.
    stage.hand(from(2, place: QueuePlace(0, offset)));
    await tester.pump();
    expect(stage.scroll.pixels, 80);
    expect(stage.topOf('Song 2'), closeTo(top, 0.1));
  });
}
