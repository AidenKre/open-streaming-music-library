import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/toast_message.dart';

import 'app_root_stage.dart';

void main() {
  _orderTests();
  _waitingTests();
  _panelTests();
  _manyStepsTest();
}

void _orderTests() {
  testWidgets('effects queued before the app root is mounted are taken in '
      'order when it is, each acknowledged once after it is done', (
    tester,
  ) async {
    final stage = RootStage(tester)..frame = 'north';
    stage.effects
      ..showToast(const ToastMessage('First.'))
      ..open(albumNo(9))
      ..open(albumNo(4))
      ..showToast(const ToastMessage('Second.'))
      ..open(externalLink);
    expect(stage.heard, isEmpty);

    await stage.show();

    expect(stage.heard, [
      'done: toast First.',
      'north opens album 9',
      'done: album 9',
      'north opens album 4',
      'done: album 4',
      'done: toast Second.',
      'north opens link',
      'done: link',
    ]);
    expect(stage.toast, 'Second.');
    expect(stage.waiting, isEmpty);
  });

  testWidgets('effects that come while a destination is being opened are taken '
      'after it, and it is not opened again', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    stage.whileOpening = (destination) {
      if (destination != albumNo(9)) return;
      stage.effects
        ..open(albumNo(4))
        ..showToast(const ToastMessage('Saved.'));
    };

    stage.effects.open(albumNo(9));
    await stage.settle();

    expect(stage.heard, [
      'north opens album 9',
      'done: album 9',
      'north opens album 4',
      'done: album 4',
      'done: toast Saved.',
    ]);
    expect(stage.toast, 'Saved.');
  });

  testWidgets('a destination that fails to open is not tried again, and what '
      'is behind it is still done', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    stage.whileOpening = (destination) {
      if (destination == albumNo(9)) throw StateError('no page');
    };
    final errors = <Object>[];

    runZonedGuarded(
      () => stage.effects
        ..open(albumNo(9))
        ..open(albumNo(4))
        ..showToast(const ToastMessage('Saved.')),
      (error, _) => errors.add(error),
    );
    await stage.settle();

    expect(errors, [isStateError]);
    expect(stage.heard, [
      'north opens album 9',
      'done: album 9',
      'north opens album 4',
      'done: album 4',
      'done: toast Saved.',
    ]);
    expect(stage.waiting, isEmpty);
  });
}

void _waitingTests() {
  testWidgets('without a frame destinations stay queued and a toast behind '
      'them is shown; a frame that comes opens them, and after it has left the '
      'next one waits again', (tester) async {
    final stage = RootStage(tester);
    await stage.show();

    stage.effects
      ..open(albumNo(9))
      ..open(albumNo(4))
      ..showToast(const ToastMessage('Saved.'));
    await stage.settle();
    expect(stage.toast, 'Saved.');
    expect(stage.heard, ['done: toast Saved.']);
    expect(stage.waiting, ['album 9', 'album 4']);

    stage.heard.clear();
    stage.frame = 'north';
    await stage.settle();
    expect(stage.heard, [
      'north opens album 9',
      'done: album 9',
      'north opens album 4',
      'done: album 4',
    ]);
    expect(stage.waiting, isEmpty);

    stage.heard.clear();
    stage.frame = null;
    await stage.settle();
    stage.effects.open(albumNo(7));
    await stage.settle();
    expect(stage.heard, isEmpty);
    expect(stage.waiting, ['album 7']);
  });

  testWidgets('a frame that takes the place of another in one step opens what '
      'comes next', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();

    stage.frame = 'south';
    await stage.settle();
    stage.effects.open(albumNo(9));
    await stage.settle();

    expect(stage.heard, ['south opens album 9', 'done: album 9']);
    expect(stage.waiting, isEmpty);
  });
}

void _panelTests() {
  testWidgets('a destination that takes the place of the screen cancels the '
      'open question once and is then opened, and an external link leaves it '
      'open', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    stage.prompts.publish(stage.prompt('Delete?'));
    await stage.settle();

    stage.effects.open(externalLink);
    await stage.settle();
    expect(stage.heard, ['north opens link', 'done: link']);
    expect(stage.question, 'Delete?');

    stage.heard.clear();
    stage.effects.open(albumNo(9));
    await stage.settle();
    expect(stage.heard, [
      'cancelled Delete?',
      'north opens album 9',
      'done: album 9',
    ]);
    expect(stage.question, isNull);
    expect(stage.activePrompt, isNull);
  });

  testWidgets('a question asked before a destination that takes the place of '
      'the screen, in one step with it, is cancelled before that opens', (
    tester,
  ) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();

    stage.effects.showToast(const ToastMessage('Saved.'));
    stage.prompts.publish(stage.prompt('Delete?'));
    stage.effects.open(albumNo(9));
    await stage.settle();

    expect(stage.heard, [
      'done: toast Saved.',
      'cancelled Delete?',
      'north opens album 9',
      'done: album 9',
    ]);
    expect(stage.question, isNull);
    expect(stage.activePrompt, isNull);
  });

  testWidgets('while a panel may not be left a destination that takes the '
      'place of the screen opens nothing and does not stay queued', (
    tester,
  ) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    final sending = stage.area.enter(
      blursPage: false,
      coversPlayer: false,
      cancel: () {
        stage.heard.add('asked');
        return false;
      },
      remove: () {},
    );

    stage.effects
      ..open(albumNo(9))
      ..open(externalLink);
    await stage.settle();
    expect(stage.heard, [
      'asked',
      'done: album 9',
      'north opens link',
      'done: link',
    ]);
    expect(stage.waiting, isEmpty);

    stage.heard.clear();
    sending.leave();
    stage.effects.open(albumNo(4));
    await stage.settle();
    expect(stage.heard, ['north opens album 4', 'done: album 4']);
  });
}

void _manyStepsTest() {
  testWidgets('over many steps, with frames that come, go and change, each '
      'destination is opened once and in order by the frame there is, and each '
      'toast is shown at once', (tester) async {
    final stage = RootStage(tester);
    await stage.show();
    final random = Random(11);
    final opened = <({String frame, Destination destination})>[];
    final waiting = <int>[];
    String? frame;
    var albums = 0;
    var toasts = 0;

    for (var step = 0; step < 100; step++) {
      switch (random.nextInt(4)) {
        case 0 || 1:
          for (var more = random.nextInt(3); more >= 0; more--) {
            stage.effects.open(albumNo(++albums));
            waiting.add(albums);
          }
        case 2:
          stage.effects.showToast(ToastMessage('Step $step.'));
          toasts++;
          await stage.settle();
          expect(stage.toast, 'Step $step.');
        case 3:
          stage.frame = frame = [null, 'north', 'south'][random.nextInt(3)];
      }
      if (frame != null) {
        opened.addAll([
          for (final id in waiting) (frame: frame, destination: albumNo(id)),
        ]);
        waiting.clear();
      }
      await stage.settle();

      final reason = 'step $step';
      expect(stage.opened, opened, reason: reason);
      expect(
        stage.acknowledged,
        hasLength(opened.length + toasts),
        reason: reason,
      );
      expect(stage.waiting, [
        for (final id in waiting) 'album $id',
      ], reason: reason);
    }
    expect(
      stage.acknowledged.toSet(),
      hasLength(stage.acknowledged.length),
      reason: 'each once',
    );
    expect(opened, hasLength(greaterThan(50)));
  });
}
