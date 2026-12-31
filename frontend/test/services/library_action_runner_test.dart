import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/fake_library_actions.dart';
import '../helpers/fake_recents_pager.dart' show track;
import '../helpers/queued_toasts.dart';
import '../helpers/run_async_until.dart';

const _album = AlbumScope(artistId: 1, albumId: 2);
const _startFailed = "Couldn't start playback.";
const _deleteFailed = "Couldn't delete the downloads.";

/// Live data the view model watches.
class _LiveCount extends Notifier<int> {
  @override
  int build() => 0;

  void add() => state++;
}

final _liveCountProvider = NotifierProvider<_LiveCount, int>(_LiveCount.new);

/// A view model whose state is whether it is busy.
class _PageViewModel extends ViewModel<bool> {
  late final runner = LibraryActionRunner(
    () => ref,
    onBusy: (busy) {
      state = busy;
      _busy.add(busy);
      _onBusy?.call(busy);
    },
  );

  /// The live count each `build` saw.
  final built = <int>[];

  @override
  bool build() {
    built.add(ref.watch(_liveCountProvider));
    return runner.busy;
  }
}

final _pageProvider = NotifierProvider.autoDispose<_PageViewModel, bool>(
  _PageViewModel.new,
);

late ProviderContainer _container;
late FakeLibraryActions _actions;
late ProviderSubscription<bool> _page;
late LibraryActionRunner _runner;

/// Every busy value the view model was given, in order.
late List<bool> _busy;

/// What a test does when the view model is given a busy value.
void Function(bool busy)? _onBusy;

List<(String, String?)> _toastTexts() => [
  for (final toast in queuedToasts(_container))
    (toast.message, toast.action?.label),
];

/// The view model's next end of an action, waited for from [trigger] on.
Future<void> _untilIdle(void Function() trigger) async {
  final idle = Completer<void>();
  _onBusy = (busy) {
    if (!busy && !idle.isCompleted) idle.complete();
  };
  trigger();
  await idle.future;
  _onBusy = null;
}

Future<void> _endViewModel() async {
  _page.close();
  await _container.pump();
  expect(_container.exists(_pageProvider), isFalse);
}

void main() {
  setUp(() {
    _busy = [];
    _onBusy = null;
    _actions = FakeLibraryActions();
    _container = ProviderContainer.test(
      overrides: [libraryActionsProvider.overrideWithValue(_actions)],
    );
    _page = _container.listen(_pageProvider, (_, _) {});
    _runner = _container.read(_pageProvider.notifier).runner;
  });

  _outcomeTests();
  _busyTests();
  _tapTests();
  _tryAgainTests();
  _downloadTests();
  _pickedDownloadTests();
  _pickedDeleteTests();
  _endedTests();
}

void _outcomeTests() {
  group('the toast after', () {
    for (final (outcome, toasts)
        in <(PlaybackOutcome, List<(String, String?)>)>[
          (const Accepted(3), []),
          (const Superseded(), []),
          (const RejectedEmpty(), [('Nothing to play here right now.', null)]),
          (
            const RejectedUnplayableOffline(isOffline: true),
            [('Nothing here plays offline.', null)],
          ),
          (const Failed('no sound'), [(_startFailed, 'Try again')]),
        ]) {
      test('$outcome', () async {
        expect(await _runner.run((_) async => outcome), same(outcome));
        expect(_toastTexts(), toasts);
      });
    }
  });
}

void _busyTests() {
  test('while a start is held open every other one is ignored; after it a '
      'start works again', () async {
    final held = Completer<PlaybackOutcome>();
    final first = _runner.run((_) => held.future);

    expect(await _runner.run((actions) => actions.play(_album)), isNull);
    expect(
      await _runner.runOrTell(
        (actions) => actions.deleteDownloads(_album),
        failure: _deleteFailed,
      ),
      isFalse,
    );
    expect(_actions.calls, isEmpty);
    expect(_busy, [true]);

    held.complete(const Accepted(1));
    await first;
    expect(
      await _runner.run((actions) => actions.shuffle(_album)),
      isA<Accepted>(),
    );
    expect(_actions.calls, ['shuffle album(1,2)']);
    expect(_busy, [true, false, true, false]);
    expect(queuedToasts(_container), isEmpty);
  });

  test('a start held open while the view model is built again still blocks '
      'every other one, and its end is heard', () async {
    final held = Completer<PlaybackOutcome>();
    final first = _runner.run((_) => held.future);
    _container.read(_liveCountProvider.notifier).add();
    await _container.pump();

    final page = _container.read(_pageProvider.notifier);
    expect(page.built, [0, 1]);
    expect(_page.read(), isTrue);
    expect(
      await page.runner.run((actions) => actions.addToQueue(_album)),
      isNull,
    );
    expect(_actions.calls, isEmpty);

    held.complete(const Accepted(1));
    await first;
    expect(_page.read(), isFalse);
    expect(_busy, [true, false]);
    await page.runner.run((actions) => actions.addToQueue(_album));
    expect(_actions.calls, ['addToQueue album(1,2)']);
  });

  for (final (label, action)
      in <(String, Future<PlaybackOutcome> Function(LibraryActionControls))>[
        ('failed', (_) async => const Failed('no sound')),
        ('threw', (_) async => throw StateError('no queue')),
        ('threw before its first wait', (_) => throw StateError('no queue')),
      ]) {
    test('after an action that $label a start works again', () async {
      expect(await _runner.run(action), isA<Failed>());
      expect(_toastTexts(), [(_startFailed, 'Try again')]);

      await _runner.run((actions) => actions.play(_album));
      expect(_actions.calls, ['play album(1,2)']);
      expect(_busy, [true, false, true, false]);
    });
  }

  test('a start made on hearing that the last one ended is run', () async {
    final next = Completer<PlaybackOutcome?>();
    _onBusy = (busy) {
      if (busy || next.isCompleted) return;
      next.complete(_runner.run((actions) => actions.play(_album)));
    };
    await _runner.run((_) async => const Superseded());

    expect(await next.future, isA<Accepted>());
    expect(_busy, [true, false, true, false]);
  });
}

void _tryAgainTests() {
  test('Try again pressed twice runs the action once more', () async {
    final again = Completer<PlaybackOutcome>();
    var runs = 0;
    await _runner.run((_) async {
      runs++;
      return runs == 1 ? const Failed('no sound') : again.future;
    });
    final tryAgain = queuedToasts(_container).single.action!.onPressed;

    await _untilIdle(() {
      tryAgain();
      tryAgain();
      again.complete(const Accepted(1));
    });
    expect(runs, 2);
    expect(_busy, [true, false, true, false]);
    expect(
      queuedToasts(_container),
      hasLength(1),
      reason: 'the second run was accepted',
    );
  });

  test(
    'Try again runs the action of its own toast, not the last one',
    () async {
      final runs = <String>[];
      Future<PlaybackOutcome> failing(String name) async {
        runs.add(name);
        return const Failed('no sound');
      }

      await _runner.run((_) => failing('album'));
      await _runner.run((_) => failing('artist'));

      await _untilIdle(queuedToasts(_container).first.action!.onPressed);
      expect(runs, ['album', 'artist', 'album']);
    },
  );

  test('Try again works after the view model has ended', () async {
    var runs = 0;
    await _runner.run((_) async {
      runs++;
      return const Failed('no sound');
    });
    await _endViewModel();

    await waitForEmission<List<QueuedEffect>>(
      subscribe: (onValue) => _container
          .listen(effectsQueueProvider, (_, queued) => onValue(queued))
          .close,
      matches: (queued) => queued.length == 2,
      trigger: queuedToasts(_container).single.action!.onPressed,
    );
    expect(runs, 2);
    expect(_toastTexts().last, (_startFailed, 'Try again'));
    expect(_busy, [true, false]);
  });
}

void _pickedDownloadTests() {
  test('picked tracks are downloaded once: what is pressed while they are read '
      'or queued is ignored', () async {
    final read = Completer<List<TrackUI>>();
    final first = _runner.downloadPicked(() => read.future);
    expect(await _runner.downloadPicked(() async => [track('b')]), isFalse);
    expect(_actions.calls, isEmpty);

    read.complete([track('c'), track('a')]);
    expect(await first, isTrue);
    expect(_actions.calls, ['download tracks(c,a)']);
    expect(_toastTexts(), [('Downloads queued.', null)]);
    expect(_busy, [true, false]);
  });

  test('picked tracks that cannot be read, or are gone, are told as not '
      'queued', () async {
    expect(
      await _runner.downloadPicked(() async => throw StateError('disk')),
      isFalse,
    );
    expect(_actions.calls, isEmpty);
    _actions.downloadResult = null;
    expect(await _runner.downloadPicked(() async => []), isFalse);
    expect(_toastTexts(), [
      ("Couldn't queue the downloads.", null),
      ("Couldn't queue the downloads.", null),
    ]);
  });
}

void _downloadTests() {
  test('a download action that goes through is silent; one that fails shows '
      'its sentence without Try again', () async {
    expect(
      await _runner.runOrTell(
        (actions) => actions.download(_album),
        failure: "Couldn't queue the downloads.",
      ),
      isTrue,
    );
    expect(_actions.calls, ['download album(1,2)']);
    expect(queuedToasts(_container), isEmpty);

    expect(
      await _runner.runOrTell(
        (_) async => throw StateError('disk'),
        failure: _deleteFailed,
      ),
      isFalse,
    );
    expect(queuedToasts(_container), const [ToastMessage(_deleteFailed)]);
    expect(_busy, [true, false, true, false]);
  });

  test('a download tells what became of it, and that it could not be queued '
      'when the library has none of its tracks', () async {
    for (final (result, message, isThere) in [
      ((queued: 2, underWay: 1), 'Downloads queued.', true),
      ((queued: 0, underWay: 2), 'Already downloading.', true),
      ((queued: 0, underWay: 0), 'Already on this device.', true),
      (null, "Couldn't queue the downloads.", false),
    ]) {
      _actions.downloadResult = result;
      for (final quality in [null, '128']) {
        expect(await _runner.download(_album, quality: quality), isThere);
        expect(queuedToasts(_container).last, ToastMessage(message));
      }
    }
    expect(queuedToasts(_container), hasLength(8));
  });

  test('a held download action blocks a start until it has ended', () async {
    final held = Completer<void>();
    final download = _runner.runOrTell(
      (_) => held.future,
      failure: _deleteFailed,
    );
    expect(await _runner.run((actions) => actions.play(_album)), isNull);
    expect(_actions.calls, isEmpty);

    held.complete();
    expect(await download, isTrue);
    await _runner.run((actions) => actions.play(_album));
    expect(_actions.calls, ['play album(1,2)']);
  });
}

void _endedTests() {
  test('a view model that ended while its actions ran hears nothing more, and '
      'the toast is queued', () async {
    final held = Completer<PlaybackOutcome>();
    final start = _runner.run((_) => held.future);
    await _endViewModel();
    held.complete(const RejectedEmpty());

    expect(await start, isA<RejectedEmpty>());
    expect(_busy, [true]);
    expect(_toastTexts(), [('Nothing to play here right now.', null)]);
  });

  test('a view model that ended while a delete ran hears nothing more, and '
      'the toast is queued', () async {
    final held = Completer<void>();
    final delete = _runner.runOrTell(
      (_) => held.future,
      failure: _deleteFailed,
    );
    await _endViewModel();
    held.completeError(StateError('disk'));

    expect(await delete, isFalse);
    expect(_busy, [true]);
    expect(queuedToasts(_container), const [ToastMessage(_deleteFailed)]);
  });

  test('an action ends quietly when the whole session ended first', () async {
    final held = Completer<PlaybackOutcome>();
    final start = _runner.run((_) => held.future);
    _container.dispose();
    held.complete(const RejectedEmpty());

    expect(await start, isA<RejectedEmpty>());
    expect(_busy, [true]);
  });
}

void _pickedDeleteTests() {
  test('picked tracks of which none is on the device any more bring no '
      'question', () async {
    var isDeleted = false;
    await _runner.askToDeletePicked(
      () async => [track('a')],
      isWanted: () => true,
      onDeleted: () => isDeleted = true,
    );
    expect(_container.read(activePromptProvider), isNull);
    expect(_actions.calls, isEmpty);
    expect(isDeleted, isFalse);
    expect(_runner.busy, isFalse);
  });
}

Future<PlaybackOutcome> Function(LibraryActionControls) _song(String uuid) =>
    (actions) => actions.playFromList([track(uuid)], 0, source: 'library');

void _tapTests() {
  test('a second song is tapped while the first is being started: the second '
      'plays, and the page stays busy until both have ended', () async {
    final first = Completer<void>();
    _actions.startGate = first.future;
    final tapped = _runner.tap(_song('b'));
    final second = Completer<void>();
    _actions.startGate = second.future;
    final again = _runner.tap(_song('a'));
    expect(_actions.calls, [
      'playFromList b @0 library',
      'playFromList a @0 library',
    ]);
    expect(await _runner.run((actions) => actions.play(_album)), isNull);

    first.complete();
    await tapped;
    expect(_runner.busy, isTrue);
    expect(_busy, [true]);
    second.complete();
    await again;
    expect(_runner.busy, isFalse);
    expect(_busy, [true, false]);
  });

  test('a tap counts while another action is out, and Try again of a failed '
      'one is a tap too', () async {
    final held = Completer<void>();
    final delete = _runner.runOrTell(
      (_) => held.future,
      failure: _deleteFailed,
    );
    var runs = 0;
    Future<PlaybackOutcome> failing(LibraryActionControls _) async {
      runs++;
      return const Failed('no sound');
    }

    expect(await _runner.tap(failing), isA<Failed>());
    queuedToasts(_container).single.action!.onPressed();
    expect(runs, 2);
    held.complete();
    await delete;
  });
}
