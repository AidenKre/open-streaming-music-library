// The server has another file of the previewed library track by now, and no
// sync has brought it.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/quality_presets.dart';

import '../helpers/fake_audio_focus.dart' show RelinquishingOwner;
import '../helpers/library_fixture.dart';
import '../helpers/preview_harness.dart';
import '../helpers/running_queue.dart' show TrackServer;
import '../helpers/stub_track_sync.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';

const _track = LibraryTrackPreview('t1');
const _length = Duration(minutes: 3);
const _place = Duration(seconds: 20);
const _broken = EngineTransportState(true, EngineProcessingState.idle);

void main() {
  _newFileTests();
  _onceTests();
  _nothingNewTests();
  _meanwhileTests();
}

/// Previews of t1 and t2, whose files are of version 1 here, on a device that
/// cannot play ALAC. The server has a file of version 2 of t1, in ALAC.
class _Preview extends PreviewHarness {
  _Preview._(AppDatabase db, this.server, this.sync)
    : super(
        localSources: LocalSourcePolicy(
          codecs: const CodecSupport({
            AudioCodecFamily.flac,
            AudioCodecFamily.aac,
          }),
        ),
        serverFileOf: db.serverFileOf,
        overrides: [
          databaseProvider.overrideWithValue(db),
          tracksApiProvider.overrideWithValue(server),
          trackSyncProvider.overrideWith(() => sync),
          offlineModeProvider.overrideWith(() => TestOffline(false)),
        ],
      );

  static Future<_Preview> create() async {
    final db = testDatabase();
    await LibraryFixture(db).insertSingles(['t1', 't2']);
    for (final uuid in ['t1', 't2']) {
      await db.raiseServerFile(uuid, (version: 1, codec: 'flac'));
    }
    final server = TrackServer();
    server.fileVersions['t1'] = 2;
    server.codecs['t1'] = 'alac';
    return _Preview._(db, server, RecordingTrackSync());
  }

  final TrackServer server;
  final RecordingTrackSync sync;

  /// The version and the quality in each address that was loaded.
  List<(String?, String?)> get addresses => [
    for (final Uri(:queryParameters) in engine.loads)
      (queryParameters['v'], queryParameters['quality']),
  ];

  /// t1 is played, and its address is about to be refused.
  Future<void> loading() => startLoading(() => unawaited(player.play(_track)));

  /// t1 plays up to [_place].
  Future<void> playing() async {
    await startPlaying(() => unawaited(player.play(_track)), duration: _length);
    engine.emitPosition(_place);
  }

  /// The file cannot be read on.
  void breakOff() => engine.emit(_broken);

  /// Runs [fail] and waits until the server is asked. It answers once the
  /// returned function is called, which waits for what comes of it.
  Future<Future<void> Function()> asking(void Function() fail) async {
    final answer = server.heldAnswer = Completer<void>();
    fail();
    while (server.asked.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    return () async {
      answer.complete();
      await pumpEventQueue(times: 100);
    };
  }
}

const _old = ('1', null);
const _new = ('2', transcodedFallbackQuality);

void _newFileTests() {
  test('a refused preview plays the file that the server has by now, from its '
      'beginning', () async {
    final preview = await _Preview.create();
    await preview.loading();
    await preview.startPlaying(preview.engine.failLoad, duration: _length);

    expect(preview.addresses, [_old, _new]);
    expect(preview.engine.seeks, isEmpty);
    expect(preview.engine.plays, 1);
    expect(preview.playerState.position, Duration.zero);
    expect(preview.playerState.duration, _length);
    expect(preview.server.asked, ['t1']);
    expect(preview.sync.freshSyncs, 1);
  });

  test('a preview whose file is replaced while it plays goes on in the new one '
      'from the same place', () async {
    final preview = await _Preview.create();
    await preview.playing();
    await preview.startLoading(preview.breakOff);
    expect(preview.playerState.message, isNull);
    preview.engine.finishLoad(_length);
    await preview.until(PreviewStatus.playing);

    expect(preview.addresses, [_old, _new]);
    // Stopped first: a player that still wants to play would sound from 0:00.
    expect(preview.engine.stops, 1);
    expect(preview.engine.seeks, [_place]);
    expect(preview.engine.plays, 2);
    expect(preview.playerState.position, _place);
    expect(preview.server.asked, ['t1']);
  });
}

void _onceTests() {
  test('a new file that is refused as well fails without another question, and '
      'the next press of Play asks once more', () async {
    final preview = await _Preview.create();
    await preview.loading();
    await preview.startLoading(preview.engine.failLoad);
    preview.server.fileVersions['t1'] = 3;
    preview.engine.failLoad();
    await preview.until(PreviewStatus.failed);
    expect(preview.server.asked, ['t1']);

    await preview.startLoading(() => unawaited(preview.player.resume()));
    await preview.startPlaying(preview.engine.failLoad);
    expect(preview.server.asked, ['t1', 't1']);
    expect(
      [for (final (version, _) in preview.addresses) version],
      ['1', '2', '2', '3'],
    );
  });

  test('a file replaced twice while it plays is asked about once, or once more '
      'after a pause and Play', () async {
    for (final pressed in [false, true]) {
      final preview = await _Preview.create();
      await preview.playing();
      await preview.startPlaying(preview.breakOff);
      if (pressed) {
        await preview.player.pause();
        await preview.player.resume();
      }
      preview.server.fileVersions['t1'] = 3;
      if (pressed) {
        await preview.startPlaying(preview.breakOff);
      } else {
        preview.breakOff();
        await preview.until(PreviewStatus.failed);
      }
      expect(preview.server.asked, hasLength(pressed ? 2 : 1));
    }
  });
}

void _nothingNewTests() {
  for (final (what, version) in const [
    ('has the same file', 1),
    ('does not answer', null),
  ]) {
    test('when the server $what, a refused preview says that it could not '
        'play, and the music goes on', () async {
      final preview = await _Preview.create();
      final music = RelinquishingOwner('queue');
      preview.focus.bind(AudioOutput.queue, music);
      if (version == null) {
        preview.server.fileVersions.remove('t1');
      } else {
        preview.server.fileVersions['t1'] = version;
      }
      final loading = preview.loading();
      await pumpEventQueue();
      music.acknowledge();
      await loading;
      final answer = await preview.asking(preview.engine.failLoad);
      expect(preview.playerState.status, PreviewStatus.loading);
      expect(music.returns, 0);

      await answer();
      expect(preview.playerState.status, PreviewStatus.failed);
      expect(music.returns, 1);
      expect(preview.addresses, [_old]);
      expect(preview.sync.freshSyncs, 0);
    });
  }

  test('a refused staged upload asks nothing', () async {
    final preview = await _Preview.create();
    await preview.startLoading(
      () => unawaited(preview.player.play(const StagedUploadPreview('t1'))),
    );
    preview.engine.failLoad();
    await preview.until(PreviewStatus.failed);
    expect(preview.server.asked, isEmpty);
  });
}

void _meanwhileTests() {
  test('a press on another preview while the server is asked wins', () async {
    final preview = await _Preview.create();
    await preview.loading();
    final answer = await preview.asking(preview.engine.failLoad);
    const other = LibraryTrackPreview('t2');
    await preview.startPlaying(() => unawaited(preview.player.play(other)));

    await answer();
    expect(preview.playerState.source, other);
    expect(preview.playerState.status, PreviewStatus.playing);
    expect(preview.addresses, [_old, _old]);
    expect(preview.engine.plays, 1);
  });

  test('a pause while the server is asked wins, and Play goes on in the new '
      'file from the same place', () async {
    final preview = await _Preview.create();
    await preview.playing();
    final answer = await preview.asking(preview.breakOff);
    await preview.player.pause();

    await answer();
    expect(preview.playerState.status, PreviewStatus.paused);
    expect(preview.addresses, [_old]);
    expect(preview.engine.plays, 1);

    await preview.startPlaying(() => unawaited(preview.player.resume()));
    expect(preview.addresses, [_old, _new]);
    expect(preview.engine.seeks, [_place]);
    expect(preview.server.asked, ['t1']);
  });

  test('a stop while the server is asked wins', () async {
    final preview = await _Preview.create();
    await preview.loading();
    final answer = await preview.asking(preview.engine.failLoad);
    final engine = preview.engine;
    await preview.player.close();

    await answer();
    expect(preview.playerState, const PreviewState());
    expect(preview.engines, [engine]);
    expect(engine.loads, hasLength(1));
    expect(engine.plays, 0);
    expect(preview.sync.freshSyncs, 0);
  });
}
