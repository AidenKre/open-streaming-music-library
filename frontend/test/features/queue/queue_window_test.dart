import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';

import 'queue_harness.dart';

const _tab = QueuePlacement.tab;
const _docked = QueuePlacement.docked;
const _player = QueuePlacement.player;
const _more = LoadingStatus();
const _end = ReadyStatus();
const _pageFailed = ErrorStatus(
  message: queueRowsFailedMessage,
  canRetry: true,
);

void main() {
  _stretchTests();
  _failureTests();
  _replacedTests();
}

/// 300 songs, of which song [at] plays.
Future<QueueHarness> _longQueue({int at = 150}) async {
  final h = await QueueHarness.create(songs: 300);
  await h.play(at: at);
  return h;
}

void _stretchTests() {
  test('the rows begin 40 before the current track and end 60 after it, and '
      'grow by 80 on each side until there are no more', () async {
    final h = await _longQueue();
    expect(h.listen().status, const LoadingStatus());
    var state = await h.showsRead();
    expect(state.stretch, ('Song 110', 'Song 210', 101));
    expect((state.beforeStatus, state.afterStatus), (_more, _more));

    h.commands().loadBefore();
    state = await h.shows((state) => state.rows.length > 101);
    expect(state.stretch, ('Song 30', 'Song 210', 181));
    h.commands().loadAfter();
    state = await h.shows((state) => state.rows.length > 181);
    expect(state.stretch, ('Song 30', 'Song 290', 261));

    h.commands()
      ..loadBefore()
      ..loadAfter();
    state = await h.shows((state) => state.rows.length > 261);
    expect(state.stretch, ('Song 1', 'Song 300', 300));
    expect((state.beforeStatus, state.afterStatus), (_end, _end));
    final asked = h.facts.asked;
    h.commands()
      ..loadBefore()
      ..loadAfter();
    expect(h.facts.asked, asked);
  });

  test('near an end the rows are what there is', () async {
    final h = await _longQueue(at: 3);
    var state = await h.showsRead();
    expect(state.stretch, ('Song 1', 'Song 63', 63));
    expect((state.beforeStatus, state.afterStatus), (_end, _more));

    await h.play(at: 299);
    state = await h.shows((state) => state.titles.lastOrNull == 'Song 300');
    expect(state.stretch, ('Song 259', 'Song 300', 42));
    expect((state.beforeStatus, state.afterStatus), (_more, _end));
  });

  test('in the full player the rows begin with the first track to come, also '
      'when that has started', () async {
    final h = await _longQueue();
    var state = await h.showsRead(_player);
    expect(state.stretch, ('Song 151', 'Song 210', 60));
    expect(state.rows.first.number, 1);
    expect((state.beforeStatus, state.afterStatus), (_end, _more));

    h.commands(_player).loadAfter();
    state = await h.shows(
      (state) => state.rows.length > 60,
      placement: _player,
    );
    expect(state.stretch, ('Song 151', 'Song 290', 140));

    await h.moveTo(state.entryIds.first);
    state = await h.shows(
      (state) => state.rows.first.title == 'Song 152',
      placement: _player,
    );
    expect(state.stretch, ('Song 152', 'Song 291', 140));
  });

  test('on the last track the list of the full player is empty, until one is '
      'added', () async {
    final h = await _longQueue(at: 300);
    var state = await h.shows(
      (state) => state.status is EmptyStatus,
      placement: _player,
    );
    expect(state.rows, isEmpty);
    expect(state.queuedCount, 0);
    await h.add([7]);
    state = await h.showsRead(_player);
    expect(state.stretch, ('Song 7', 'Song 7', 1));
  });

  test('a page asked for twice is read once', () async {
    final h = await _longQueue();
    await h.showsRead();
    final asked = h.facts.asked;
    h.commands()
      ..loadAfter()
      ..loadAfter();
    final state = await h.shows((state) => state.rows.length > 101);
    expect(state.stretch, ('Song 110', 'Song 290', 181));
    expect(h.facts.asked, asked + 1);
  });
}

void _failureTests() {
  test('a page that failed keeps the rows and is read again only by a '
      'retry', () async {
    final h = await _longQueue();
    await h.showsRead();
    h.facts.isFailing = true;
    h.commands().loadBefore();
    var state = await h.shows((state) => state.beforeStatus == _pageFailed);
    expect(state.stretch, ('Song 110', 'Song 210', 101));
    expect((state.status, state.afterStatus), (const ReadyStatus(), _more));

    h.facts.isFailing = false;
    final asked = h.facts.asked;
    h.commands().loadBefore();
    expect(h.facts.asked, asked);
    h.commands().retry();
    expect(h.listen().beforeStatus, _more);
    state = await h.shows((state) => state.rows.length > 101);
    expect(state.stretch, ('Song 30', 'Song 210', 181));
  });

  test('when the first rows cannot be read, a retry reads them', () async {
    final h = await _longQueue();
    h.facts.isFailing = true;
    var state = await h.shows((state) => state.status is ErrorStatus);
    expect(
      state.status,
      const ErrorStatus(message: queueLoadFailedMessage, canRetry: true),
    );
    expect(state.rows, isEmpty);
    h.facts.isFailing = false;
    h.commands().retry();
    expect(h.listen().status, const LoadingStatus());
    state = await h.showsRead();
    expect(state.stretch, ('Song 110', 'Song 210', 101));
  });
}

void _replacedTests() {
  test('an answer for a queue that was replaced meanwhile changes '
      'nothing', () async {
    final h = await _longQueue();
    await h.showsRead();
    final held = h.facts.gate = Completer<void>();
    h.commands().loadBefore();
    h.facts.gate = null;
    await h.play(at: 2, songs: [1, 2, 3]);
    expect(h.listen().rows, isEmpty);
    await h.showsRead();
    final seen = <QueueState>[];
    h.container.listen(queueStateProvider(_tab), (_, state) => seen.add(state));
    held.complete();
    // Answered after the held one.
    await h.writeTitle(3, 'Last');
    await h.shows((state) => state.titles.lastOrNull == 'Last');
    expect(seen.map((state) => state.titles), [
      ['Song 1', 'Song 2', 'Last'],
    ]);
  });

  test('once nothing plays, nothing of the queue is left', () async {
    final h = await _longQueue();
    for (final placement in [_tab, _docked, _player]) {
      await h.showsRead(placement);
    }
    h.stop();
    for (final placement in [_tab, _docked, _player]) {
      final state = await h.shows(
        (state) => state.status is EmptyStatus,
        placement: placement,
      );
      expect(state.rows, isEmpty);
      expect(state.headings, isEmpty);
      expect((state.queuedCount, state.queuedLength), (null, null));
      expect((state.place, state.canClear), (null, false));
    }
  });
}
