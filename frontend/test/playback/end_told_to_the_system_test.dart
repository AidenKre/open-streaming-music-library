// What the media session of the operating system is told when the sound ends
// by itself.
import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/now_playing_publisher.dart';
import 'package:frontend/playback/playback_engine.dart';

import '../helpers/running_queue.dart';

void main() {
  _queueEndTests();
  _noEndTests();
  _noQueueTest();
}

/// A queue of [uuids] that plays [at], and what the system is told from now.
Future<(RunningQueue, List<AudioProcessingState>)> _told(
  List<String> uuids, {
  required String at,
  List<String> downloaded = const [],
}) async {
  final queue = await RunningQueue.create(uuids, downloaded: downloaded);
  queue.container.listen(nowPlayingPublisherProvider, (_, _) {});
  await queue.start(uuids, at: at);
  final told = <AudioProcessingState>[];
  final heard = queue.mediaSession.playbackState.listen(
    (state) => told.add(state.processingState),
  );
  addTearDown(heard.cancel);
  return (queue, told);
}

AudioProcessingState _last(RunningQueue queue) =>
    queue.mediaSession.playbackState.value.processingState;

void _queueEndTests() {
  test('the end of the queue is told as ended, and a Stop after it as '
      'closed', () async {
    final (queue, _) = await _told(['a'], at: 'a');

    await queue.playToTheEnd();
    expect(_last(queue), AudioProcessingState.completed);
    expect(queue.mediaSession.playbackState.value.playing, isFalse);
    expect(queue.mediaSession.mediaItem.value?.id, 'a');

    await queue.player.stop();
    await pumpEventQueue();
    expect(_last(queue), AudioProcessingState.idle);
    expect(queue.mediaSession.mediaItem.value, isNull);
  });

  test('the end of the downloaded songs keeps the media controls', () async {
    final (queue, _) = await _told(['a', 'b'], at: 'a', downloaded: ['a']);
    queue.goOffline();
    final ids = await queue.itemIds();
    final reported = queue.nextTask('unavailable advance');

    queue.engine.emitUnavailableAdvance(
      UnavailableAdvance(itemId: ids.last, playPosition: 1),
    );
    await (await reported).settled;
    await pumpEventQueue();

    expect(_last(queue), AudioProcessingState.completed);
    expect(queue.mediaSession.mediaItem.value?.id, 'a');
  });
}

void _noEndTests() {
  test('a long queue that starts again is never told as closed', () async {
    final (queue, told) = await _told(sixtyTracks, at: 'f59');
    await queue.player.cycleQueueRepeatMode();

    await queue.playToTheEnd();
    await pumpEventQueue();

    expect(queue.state.playback.currentTrack?.uuidId, 'f0');
    expect(told, contains(AudioProcessingState.completed));
    expect(told, isNot(contains(AudioProcessingState.idle)));
  });

  test('a source that goes idle while play is wanted is told as '
      'loading', () async {
    final (queue, _) = await _told(['a'], at: 'a');

    queue.engine.emitPlayerState(
      const EngineTransportState(true, EngineProcessingState.idle),
    );
    await pumpEventQueue();

    expect(_last(queue), AudioProcessingState.loading);
  });
}

void _noQueueTest() {
  test('a late report of the engine about an emptied queue is told as '
      'closed', () {
    const late_ = AudioState(
      playback: PlaybackSlice(processing: EngineProcessingState.ready),
    );
    expect(
      AudioServiceBridge.processingStateFrom(late_),
      AudioProcessingState.idle,
    );
  });
}
