// Which period is on screen, and which answer may fill it.
import 'dart:math' show Random;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/services/app_lifecycle_service.dart';

import 'stats_harness.dart';

void main() {
  _stepTests();
  _frameTests();
  _lateAnswerTests();
  _anyOrderTests();
  _failureTests();
  _midnightTests();
}

final _listens = [
  listen(summer(2026, 10, 5), minutes: 10),
  listen(winter(2026, 11, 5), minutes: 11),
  listen(winter(2026, 12, 2), minutes: 12),
];

void _stepTests() {
  test('previous and next go one period, never past the current one, and one '
      'press goes back to that', () async {
    final h = await StatsHarness.create(_listens);
    (String, bool, bool) shown(StatsState state) =>
        (state.title, state.period!.canGoNext, state.period!.canGoToCurrent);
    expect(shown(await h.open()), ('December 2026', false, false));
    h.commands
      ..pressNext()
      ..pressCurrentPeriod();
    expect(h.stats.asked, hasLength(1));

    h.commands.pressPrevious();
    expect(h.state.numbers, isNull);
    expect(h.state.status, const LoadingStatus());
    expect((await h.showsNumbers()).listeningTime, '0 h 11 m');
    expect(shown(h.state), ('November 2026', true, true));
    h.commands.pressPrevious();
    expect((await h.showsNumbers()).listeningTime, '0 h 10 m');

    h.commands.pressNext();
    expect(shown(h.state), ('November 2026', true, true));
    h.commands
      ..pressPrevious()
      ..pressCurrentPeriod();
    expect(shown(h.state), ('December 2026', false, false));
    expect((await h.showsNumbers()).listeningTime, '0 h 12 m');
  });
}

void _frameTests() {
  test('another frame shows the period of the last day on screen, or of today '
      'when that is on screen', () async {
    final h = await StatsHarness.create(_listens);
    String after(void Function(StatsCommands commands) act) {
      act(h.commands);
      return h.state.title;
    }

    await h.open();
    expect(after((c) => c.setFrame(StatsFrame.week)), '30 Nov - 6 Dec 2026');
    expect(after((c) => c.setFrame(StatsFrame.day)), 'Thu 3 Dec 2026');
    after((c) => c.setFrame(StatsFrame.month));
    expect(after((c) => c.pressPrevious()), 'November 2026');
    expect(after((c) => c.setFrame(StatsFrame.day)), 'Mon 30 Nov 2026');
    expect(after((c) => c.setFrame(StatsFrame.allTime)), 'All time');
    expect(after((c) => c.setFrame(StatsFrame.year)), '2026');
    final asked = h.stats.asked.length;
    after((c) => c.setFrame(StatsFrame.year));
    expect(h.stats.asked, hasLength(asked));
  });
}

void _lateAnswerTests() {
  test('after two quick presses on next only the last period is filled, also '
      'when the first answer comes last', () async {
    final h = await StatsHarness.create(_listens);
    await h.open();
    h.commands
      ..pressPrevious()
      ..pressPrevious();
    await h.showsNumbers();
    h.states.clear();
    h.stats.holdsUp = true;
    final first = h.stats.asked.length;
    h.commands
      ..pressNext()
      ..pressNext();
    expect(h.stats.asked.skip(first), [
      LocalMonthRange(2026, 11),
      LocalMonthRange(2026, 12),
    ]);

    h.stats.gates[1].complete();
    await h.answered(first + 1);
    h.stats.gates[0].complete();
    await h.answered(first);
    expect(h.state.title, 'December 2026');
    expect(
      {
        for (final state in h.states)
          if (state.numbers != null) (state.title, state.listeningTime),
      },
      {('December 2026', '0 h 12 m')},
    );
  });

  test('a frame chosen while another loads is the only one filled, also when '
      'the first answer comes last', () async {
    final h = await StatsHarness.create(_listens);
    await h.open();
    h.stats.holdsUp = true;
    h.commands
      ..pressPrevious()
      ..setFrame(StatsFrame.allTime);

    h.stats.gates[1].complete();
    await h.answered(2);
    h.stats.gates[0].complete();
    await h.answered(1);
    expect(h.state.title, 'All time');
    expect(h.state.listeningTime, '0 h 33 m');
  });

  test(
    'a failure for a period that is no longer on screen is not told',
    () async {
      final h = await StatsHarness.create(_listens);
      await h.open();
      h.stats
        ..holdsUp = true
        ..fails = true;
      h.commands.pressPrevious();
      h.stats.fails = false;
      h.commands.setFrame(StatsFrame.allTime);

      h.stats.gates[0].complete();
      await h.answered(1);
      expect(h.state.status, const LoadingStatus());
      h.stats.gates[1].complete();
      await h.answered(2);
      expect(h.state.status, const ReadyStatus());
    },
  );

  test('an answer that comes after the sign-out is dropped', () async {
    final h = await StatsHarness.create(_listens);
    h.press();
    h.stats.holdsUp = true;
    h.commands.pressPrevious();
    final late = h.stats.answers.last;
    final stats = h.stats;
    h.states.clear();
    h.container.dispose();
    stats.gates.single.complete();
    // The history is closed by now, so the answer is a failure.
    await expectLater(late, throwsA(anything));
    expect(h.states, isEmpty);
  });
}

void _anyOrderTests() {
  test('whatever is pressed and whichever answer comes first, a period only '
      'ever has its own numbers', () async {
    const times = {
      ('October 2026', '0 h 10 m'),
      ('November 2026', '0 h 11 m'),
      ('December 2026', '0 h 12 m'),
      ('2026', '0 h 33 m'),
      ('All time', '0 h 33 m'),
    };
    final h = await StatsHarness.create(_listens);
    await h.open();
    h.stats.holdsUp = true;
    final random = Random(7);
    final waiting = <int>[];
    Future<void> answerOne() async {
      final index = waiting.removeAt(random.nextInt(waiting.length));
      h.stats.gates[index - 1].complete();
      await h.answered(index);
    }

    for (var step = 0; step < 60; step++) {
      final asked = h.stats.asked.length;
      switch (random.nextInt(5)) {
        case 0 when h.state.title != 'October 2026':
          h.commands.setFrame(StatsFrame.month);
          if (h.state.title != 'October 2026') h.commands.pressPrevious();
        case 1:
          h.commands.pressNext();
        case 2:
          h.commands.setFrame(
            random.nextBool() ? StatsFrame.year : StatsFrame.allTime,
          );
        case _ when waiting.isNotEmpty:
          await answerOne();
      }
      waiting.addAll([for (var i = asked; i < h.stats.asked.length; i++) i]);
    }
    while (waiting.isNotEmpty) {
      await answerOne();
    }

    expect(h.state.numbers, isNotNull);
    expect({
      for (final state in h.states)
        if (state.numbers != null) (state.title, state.listeningTime),
    }, times);
  });
}

void _failureTests() {
  test('a failed load keeps the frame and the period, and Try again loads '
      'those', () async {
    final h = await StatsHarness.create(_listens);
    await h.open();
    h.commands.retry();
    expect(h.stats.asked, hasLength(1));

    h.stats.fails = true;
    h.commands.pressPrevious();
    final failed = await h.shows((state) => state.status is ErrorStatus);
    expect(
      failed.status,
      const ErrorStatus(message: statsLoadFailedMessage, canRetry: true),
    );
    expect((failed.frame, failed.title), (StatsFrame.month, 'November 2026'));
    expect(failed.numbers, isNull);

    h.stats.fails = false;
    h.commands.retry();
    expect(h.state.status, const LoadingStatus());
    expect((await h.showsNumbers()).listeningTime, '0 h 11 m');
    expect(h.state.title, 'November 2026');
    expect(h.stats.asked.last, LocalMonthRange(2026, 11));
  });
}

void _midnightTests() {
  test('after midnight the shown day stays, and next and Today go on to the '
      'new one', () async {
    final h = await StatsHarness.create(_listens);
    final before = await h.open(StatsFrame.day);
    expect(before.period!.canGoNext, isFalse);

    h.container.read(appIsInFrontProvider.notifier).changed(false);
    h.clock.advance(const Duration(hours: 14));
    h.container.read(appIsInFrontProvider.notifier).changed(true);
    expect(h.state.title, 'Thu 3 Dec 2026');
    expect(h.state.numbers, before.numbers);
    expect(h.state.period!.canGoToCurrent, isTrue);
    h.commands.pressNext();
    expect(h.state.title, 'Fri 4 Dec 2026');
    expect(h.state.period!.canGoNext, isFalse);
  });
}
