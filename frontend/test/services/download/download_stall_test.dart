import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/download/stall_watch.dart';
import 'package:frontend/services/quality_presets.dart';

import '../../helpers/download_freeze_world.dart';
import '../../helpers/upload_manager_harness.dart' show ManualTimers;

void _watchTests() {
  late ManualTimers timers;
  late StreamController<List<int>> body;
  late List<List<int>> chunks;
  late List<Object> errors;
  late Completer<void> done;
  var cancelled = false;

  setUp(() {
    timers = ManualTimers();
    cancelled = false;
    body = StreamController(onCancel: () => cancelled = true, sync: true);
    chunks = [];
    errors = [];
    done = Completer();
  });

  tearDown(() => body.close());

  StreamSubscription<List<int>> watch() => cutWhenStalled(
    body.stream,
    timers.call,
  ).listen(chunks.add, onError: errors.add, onDone: done.complete);

  test('each chunk starts the limit again; silence past it cuts', () async {
    watch();
    final first = timers.active.single;
    expect(first.duration, downloadStallLimit);

    body.add([1]);
    expect(first.isActive, isFalse);
    expect(timers.active.single.duration, downloadStallLimit);

    timers.fire(downloadStallLimit);
    await done.future;

    expect(chunks, [
      [1],
    ]);
    expect(errors.single, isA<TimeoutException>());
    expect(cancelled, isTrue);
    expect(timers.active, isEmpty);
  });

  test('a body that ends or fails leaves no timer', () async {
    watch();
    body.addError(StateError('dropped'));
    await done.future;

    expect(errors.single, isStateError);
    expect(timers.active, isEmpty);
  });

  test('a cancel ends the watch and the source', () async {
    await watch().cancel();

    expect(cancelled, isTrue);
    expect(timers.active, isEmpty);
  });
}

void main() {
  group('the watch', _watchTests);

  test('a cancel does not wait for a source that never finishes its '
      'cancel', () async {
    final stuck = StreamController<List<int>>(
      onCancel: () => Completer<void>().future,
    );
    addTearDown(() => stuck.close().ignore());
    final timers = ManualTimers();

    await cutWhenStalled(stuck.stream, timers.call).listen(null).cancel();

    expect(timers.active, isEmpty);
  });

  test('a stalled connection puts the download back in the queue', () async {
    final world = await DownloadFreezeWorld.create();
    final manager = await world.manager();
    final listening = Completer<void>();
    final body = StreamController<List<int>>(onListen: listening.complete);
    addTearDown(body.close);
    world.body = () => body.stream;
    await manager.enqueueTracks([
      await world.track('a'),
    ], quality: originalQuality);
    await listening.future;
    body.add([1]);
    // Its retry's body ends at once, should the pool start it straight away.
    world.body = null;

    final requeued = downloadsAre(manager, (s) => s.jobs.single.isQueued);
    world.timers.fire(downloadStallLimit);
    await requeued;
    expect(world.networkFailures, 1);

    await downloadsAre(manager, (s) => s.jobs.single.isCompleted);
    expect(world.requests, 2);
    expect(world.files(), ['a.m4a']);
  });
}
