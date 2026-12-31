// Set aside, restore and undo of a pair, without the page.
import 'dart:math' show Random;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/services/duplicates/duplicates_decisions.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';

import '../../helpers/fake_duplicates_server.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/settled_decisions.dart';
import '../../helpers/test_container.dart';

void main() {
  _orderTests();
  _undoTests();
  _failureTests();
  _lostAnswerTests();
  _signOutTests();
  _anyOrderTests();
}

class _Harness {
  _Harness({String status = 'open'})
    : server = FakeDuplicatesServer(fivePairs(status: status));

  final FakeDuplicatesServer server;
  late final container = testContainer(
    overrides: [libraryToolsApiProvider.overrideWithValue(server)],
  );

  DuplicatesDecisionCommands get commands =>
      container.read(duplicatesDecisionCommandsProvider);

  PairDecision? decisionOn(String id) =>
      container.read(duplicatesDecisionsProvider)[id];

  /// Waits until nothing is being sent.
  Future<void> settled() => decisionsSettled(container);

  List<ToastMessage> get toasts => queuedToasts(container);

  List<String> get messages => [for (final toast in toasts) toast.message];

  /// The decisions as the server got them.
  List<String> get sent => [
    for (final call in server.calls)
      if (call.startsWith('dismissPair ') || call.startsWith('restorePair '))
        call,
  ];
}

const _lost =
    'The connection to the server failed, so this may not have gone through. '
    'The list is read again when the connection is back.';

NetworkException _noAnswer() => NetworkException('timeout', attemptsMade: 1);

void _orderTests() {
  test('what is decided on one pair in quick succession is sent one after the '
      'other, and another pair does not wait for it', () async {
    final h = _Harness();
    h.server.held.addAll([DuplicatesCall.dismiss, DuplicatesCall.restore]);
    final [m, f, ...] = h.server.pairs;
    h.commands.setAside(m);
    h.toasts.single.action!.onPressed();
    h.commands
      ..setAside(m)
      ..setAside(f);
    expect(h.decisionOn('m1|m2')!.shownOn, DuplicatePairStatus.dismissed);
    await turnsUntil(
      () => h.sent.length == 2,
      reason: 'the first decision on each pair is sent',
    );
    expect(h.sent, ['dismissPair m1,m2', 'dismissPair f1,f2']);

    h.server.held.clear();
    await h.server.release(DuplicatesCall.dismiss);
    await h.server.release(DuplicatesCall.dismiss);
    await h.settled();
    expect(h.sent, [
      'dismissPair m1,m2',
      'dismissPair f1,f2',
      'restorePair m1,m2',
      'dismissPair m1,m2',
    ]);
    expect(h.server.idsOn('dismissed'), ['m1|m2', 'f1|f2']);
  });
}

void _undoTests() {
  test('Undo puts the pair back once, and not after it was decided on '
      'again', () async {
    final h = _Harness();
    final m = h.server.pairs.first;
    h.commands.setAside(m);
    final toast = h.toasts.single;
    expect(toast.message, 'Marked as not duplicates');
    expect(toast.action!.label, 'Undo');
    await h.settled();
    toast.action!
      ..onPressed()
      ..onPressed();
    expect(h.decisionOn('m1|m2')!.shownOn, DuplicatePairStatus.open);
    await h.settled();
    expect(h.sent, ['dismissPair m1,m2', 'restorePair m1,m2']);
    expect(h.decisionOn('m1|m2')!.confirmed, DuplicatePairStatus.open);

    h.commands.setAside(m);
    await h.settled();
    toast.action!.onPressed();
    await h.settled();
    expect(h.server.idsOn('dismissed'), ['m1|m2']);
  });

  test('Restore moves the pair to Open and offers no Undo', () async {
    final h = _Harness(status: 'dismissed');
    h.commands.restore(h.server.pairs.first);
    await h.settled();
    expect(h.sent, ['restorePair m1,m2']);
    expect(h.messages, ['Restored to Open']);
    expect(h.toasts.single.action, isNull);
  });
}

void _failureTests() {
  test('a refused decision leaves the pair where it was and says so', () async {
    final refusal = apiError(409, 'busy');
    final h = _Harness();
    h.server.errors[DuplicatesCall.dismiss] = refusal;
    h.commands.setAside(h.server.pairs.first);
    await h.settled();
    expect(h.decisionOn('m1|m2')!.shownOn, DuplicatePairStatus.open);
    expect(
      h.messages.last,
      "Couldn't mark these as not duplicates. Nothing changed.",
    );

    final other = _Harness(status: 'dismissed');
    other.server.errors[DuplicatesCall.restore] = refusal;
    other.commands.restore(other.server.pairs.first);
    await other.settled();
    expect(other.decisionOn('m1|m2')!.shownOn, DuplicatePairStatus.dismissed);
    expect(other.messages.last, "Couldn't restore this pair. Nothing changed.");
  });

  test('an Undo that failed says so, and one of a pair that never left sends '
      'nothing', () async {
    final h = _Harness();
    h.commands.setAside(h.server.pairs.first);
    await h.settled();
    h.server.errors[DuplicatesCall.restore] = ApiException(
      500,
      '',
      servedBy: 'server',
    );
    h.toasts.first.action!.onPressed();
    await h.settled();
    expect(h.messages.last, "Couldn't undo. The pair stays under Dismissed.");
    expect(h.decisionOn('m1|m2')!.shownOn, DuplicatePairStatus.dismissed);

    final other = _Harness();
    other.server.errors[DuplicatesCall.dismiss] = apiError(409, 'busy');
    other.commands.setAside(other.server.pairs.first);
    other.toasts.single.action!.onPressed();
    await other.settled();
    expect(other.sent, ['dismissPair m1,m2']);
    expect(other.decisionOn('m1|m2')!.shownOn, DuplicatePairStatus.open);
    expect(other.messages, ['Marked as not duplicates']);
  });

  test('a pair the server does not know any more is on no list, and Undo does '
      'not bring it back', () async {
    final h = _Harness();
    final m = h.server.pairs.first;
    h.server.forget('m2');
    h.commands.setAside(m);
    await h.settled();
    expect(h.messages.last, 'This pair is no longer in your library.');
    h.toasts.first.action!.onPressed();
    expect(h.decisionOn('m1|m2')!.shownOn, isNull);
    await h.settled();
    expect(h.sent, ['dismissPair m1,m2']);
  });
}

void _lostAnswerTests() {
  test('a lost answer claims neither result, and an Undo after it is still '
      'sent', () async {
    final h = _Harness();
    h.server
      ..carriesOutFailed = true
      ..errors[DuplicatesCall.dismiss] = _noAnswer();
    final [m, f, ...] = h.server.pairs;
    h.commands.setAside(m);
    await h.settled();
    expect(h.messages.last, _lost);
    expect(h.decisionOn('m1|m2')!.isUnsure, isTrue);

    h.commands.setAside(f);
    h.toasts.last.action!.onPressed();
    await h.settled();
    expect(h.server.idsOn('dismissed'), ['m1|m2']);
    expect(h.decisionOn('f1|f2')!.isUnsure, isFalse);
    expect(h.messages, hasLength(3));
  });

  test('an answer of a proxy that got none from the server is a lost one, and '
      'one of the server itself is not', () async {
    final h = _Harness();
    final [m, f, ...] = h.server.pairs;
    for (final status in [500, 502, 503, 504, 520]) {
      h.server.errors[DuplicatesCall.dismiss] = ApiException(status, '');
      h.commands.setAside(m);
      await h.settled();
      expect(h.messages.last, _lost);
      expect(h.decisionOn('m1|m2')!.isUnsure, isTrue);
    }
    h.server.errors[DuplicatesCall.dismiss] = ApiException(
      504,
      '',
      servedBy: 'server',
    );
    h.commands.setAside(f);
    await h.settled();
    expect(h.decisionOn('f1|f2')!.isUnsure, isFalse);
  });

  test('a success that is JSON of the wrong shape is a lost answer', () async {
    final client = testApiClient(
      'http://test',
      MockClient((_) async => Response('["dismissed"]', 200)),
    );
    final h = _Harness();
    h.server.errors[DuplicatesCall.dismiss] = await client
        .postJson(['tracks', 'duplicates', 'dismiss'])
        .then<Object>((_) => fail('it was read'), onError: (Object e) => e);
    h.commands.setAside(h.server.pairs.first);
    await h.settled();
    expect(h.messages.last, _lost);
    expect(h.decisionOn('m1|m2')!.isUnsure, isTrue);
  });

  test('after a lost answer a refused Undo does not say where the pair '
      'is', () async {
    final h = _Harness();
    h.server
      ..errors[DuplicatesCall.dismiss] = _noAnswer()
      ..errors[DuplicatesCall.restore] = apiError(409, 'busy');
    h.commands.setAside(h.server.pairs.first);
    h.toasts.single.action!.onPressed();
    await h.settled();
    expect(h.messages, ['Marked as not duplicates', _lost]);
    expect(h.decisionOn('m1|m2')!.isUnsure, isTrue);

    // A new decision on it is judged by its own answer.
    h.server.errors[DuplicatesCall.dismiss] = apiError(409, 'busy');
    h.commands.setAside(h.server.pairs.first);
    await h.settled();
    expect(
      h.messages.last,
      "Couldn't mark these as not duplicates. Nothing changed.",
    );
  });
}

void _signOutTests() {
  test('after the sign-out nothing more is sent, and a new sign-in knows none '
      'of it', () async {
    final h = _Harness();
    h.server.held.add(DuplicatesCall.dismiss);
    h.commands.setAside(h.server.pairs.first);
    final undo = h.toasts.single.action!.onPressed;
    await turnsUntil(
      () => h.server.waiting(DuplicatesCall.dismiss) == 1,
      reason: 'the decision is sent',
    );
    undo();
    h.container.dispose();
    await h.server.release(DuplicatesCall.dismiss);
    undo();
    await pumpEventQueue();
    expect(h.sent, ['dismissPair m1,m2']);

    final next = _Harness();
    expect(next.container.read(duplicatesDecisionsProvider), isEmpty);
  });
}

void _anyOrderTests() {
  test('whatever is pressed and refused, in the end each pair is shown where '
      'the server has it', () async {
    final h = _Harness();
    final random = Random(5);
    final ids = h.server.idsOn('open');
    DuplicatePairStatus shownOn(String id) =>
        h.decisionOn(id)?.shownOn ?? DuplicatePairStatus.open;
    for (var step = 0; step < 80; step++) {
      final id = ids[random.nextInt(ids.length)];
      final pair = fivePairs()[ids.indexOf(id)];
      h.server.errors.clear();
      if (random.nextInt(4) == 0) {
        h.server.errors[DuplicatesCall.dismiss] = apiError(409, 'busy');
      }
      if (random.nextInt(4) == 0) {
        h.server.errors[DuplicatesCall.restore] = apiError(409, 'busy');
      }
      switch (random.nextInt(3)) {
        case 0 when shownOn(id) == DuplicatePairStatus.open:
          h.commands.setAside(pair);
        case 1 when shownOn(id) == DuplicatePairStatus.dismissed:
          h.commands.restore(pair);
        case _:
          h.toasts
              .where((toast) => toast.action != null)
              .lastOrNull
              ?.action!
              .onPressed();
      }
      if (random.nextBool()) await h.settled();
    }
    await h.settled();
    for (final status in DuplicatePairStatus.values) {
      expect([
        for (final id in ids)
          if (shownOn(id) == status) id,
      ], h.server.idsOn(status.name));
    }
  });
}
