import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:just_audio/just_audio.dart' as ja;

import '../helpers/follow_stream.dart';
import '../helpers/playlist_audio_plugin.dart';
import '../helpers/server_binding.dart' show SettablePermit;

const _token = 'media-token-A';

QueuePlaybackEntry _entry(int itemId, {String? file}) => QueuePlaybackEntry(
  itemId: itemId,
  queueType: QueueItemTypes.main,
  canonicalPosition: itemId,
  playPosition: itemId,
  uuidId: 'u$itemId',
  filePath: file,
);

class _Setup {
  _Setup({bool mayUseToken = true})
    : permit = SettablePermit(allow: mayUseToken) {
    engine = JustAudioEngine(
      player,
      streamBaseUrl: 'http://server:9',
      streamMediaToken: _token,
      mediaTokenPermit: permit,
      localSources: localSources,
      log: logged.add,
    );
    addTearDown(engine.dispose);
  }

  final player = PlaylistAudioPlugin();
  final SettablePermit permit;
  final localSources = LocalSourcePolicy();
  final logged = <String>[];
  late final JustAudioEngine engine;

  PlayingSound get sound => engine.playingSound!;

  Future<void> seed(
    List<QueuePlaybackEntry> entries, {
    PlaybackSourceKind? kind,
  }) async {
    await engine.setSeed(
      entries,
      currentItemId: entries.first.itemId,
      currentSourceKind: kind,
    );
    expect(await engine.whenApplied(), isTrue);
  }
}

String _stream(int itemId) =>
    'http://server:9/tracks/u$itemId/stream?access_token=$_token';

void _addresses() {
  test('each track is published with its file or its stream', () async {
    final setup = _Setup();
    final next = followStream(setup.engine.playingSounds);
    final first = next();
    await setup.seed([_entry(1, file: '/music/a b.flac'), _entry(2)]);
    expect(await first, setup.sound);
    expect(setup.sound.itemId, 1);
    expect(setup.sound.trackUuid, 'u1');
    expect('${setup.sound.address}', 'file:///music/a%20b.flac');

    final id = setup.sound.id;
    setup.player.moveTo(1);
    expect(await next(), setup.sound);
    expect(setup.sound.itemId, 2);
    expect(setup.sound.trackUuid, 'u2');
    expect('${setup.sound.address}', _stream(2));
    expect(setup.sound.id, isNot(id));
  });

  test('a track that gets the media token later is published again', () async {
    final setup = _Setup(mayUseToken: false);
    await setup.seed([_entry(1), _entry(2)]);
    final before = setup.sound;
    expect('${before.address}', 'http://server:9/tracks/u1/stream');
    setup.permit.allow = true;
    await setup.engine.refreshWithheldMediaTokens();
    await setup.engine.whenApplied();
    expect('${setup.sound.address}', _stream(1));
    expect(setup.sound.itemId, 1);
    expect(setup.sound.id, isNot(before.id));
  });

  test('a stream in place of a failed download is published', () async {
    final setup = _Setup();
    final entry = _entry(1, file: '/music/a.flac');
    await setup.seed([entry]);
    final before = setup.sound;
    setup.localSources.suspect('u1', '/music/a.flac');
    await setup.engine.refreshLoadedSourcesForAvailabilityChanges([entry]);
    await setup.engine.whenApplied();
    expect('${setup.sound.address}', _stream(1));
    expect(setup.sound.id, isNot(before.id));
  });
}

void _jumps() {
  final jumps = <String, Future<void> Function(_Setup setup)>{
    'a seek': (setup) => setup.engine.seek(const Duration(seconds: 30)),
    'a seek with a queue edit behind it': (setup) async {
      await setup.engine.seek(const Duration(seconds: 30));
      await setup.engine.addEntries([_entry(3)]);
    },
    'a skip to the start of the same item': (setup) =>
        setup.engine.seekToItem(1),
    'a restart by repeat one': (setup) async {
      setup.player.tick(const Duration(seconds: 170));
      setup.player.playOnAt(0);
    },
  };
  for (final MapEntry(key: name, value: jump) in jumps.entries) {
    test('$name gives the same address as another sound', () async {
      final setup = _Setup();
      await setup.seed([_entry(1), _entry(2)]);
      final before = setup.sound;
      await jump(setup);
      await setup.engine.whenApplied();
      expect(setup.sound.id, isNot(before.id));
      expect(setup.sound.address, before.address);
    });
  }

  test('a position that steps back more than a second is published as another '
      'sound, once', () async {
    final setup = _Setup();
    await setup.seed([_entry(1), _entry(2)]);
    setup.player.tick(const Duration(seconds: 45));
    // The next track is reported while the position is still that of the
    // one before it.
    setup.player.moveTo(1);
    final early = setup.sound;
    setup.player.tick(const Duration(milliseconds: 200));
    final followed = setup.sound;
    expect(followed.itemId, 2);
    expect(followed.id, isNot(early.id));

    setup.player.tick(const Duration(seconds: 3));
    setup.player.tick(const Duration(milliseconds: 2500));
    expect(setup.sound, followed);

    setup.player.tick(const Duration(seconds: 45));
    final published = <PlayingSound?>[];
    final changes = setup.engine.playingSounds.listen(published.add);
    addTearDown(changes.cancel);
    await setup.engine.seek(const Duration(seconds: 10));
    await setup.engine.whenApplied();
    setup.player.tick(const Duration(seconds: 11));
    await pumpEventQueue();
    expect(published, [setup.sound]);
  });

  test('playing on to the next track publishes it once', () async {
    final setup = _Setup();
    await setup.seed([_entry(1), _entry(2)]);
    final published = <PlayingSound?>[];
    final changes = setup.engine.playingSounds.listen(published.add);
    addTearDown(changes.cancel);
    setup.player.playOnAt(1);
    setup.player.tick(const Duration(seconds: 1));
    await setup.engine.whenApplied();
    expect(published, [setup.sound]);
    expect(setup.sound.itemId, 2);
  });

  test('a change around the playing track leaves its sound as it is', () async {
    final setup = _Setup();
    await setup.seed([_entry(2), _entry(4)]);
    final before = setup.sound;
    setup.player.tick(const Duration(seconds: 3));
    await setup.engine.addEntries([_entry(1), _entry(3)]);
    await setup.engine.removeItem(4);
    await setup.engine.pause();
    await setup.engine.whenApplied();
    setup.player.tick(const Duration(seconds: 4));
    expect(setup.sound, before);
  });
}

void _secrecy() {
  test('the address is in no text of the sound and in no log line', () async {
    final setup = _Setup();
    await setup.seed([_entry(1), _entry(2, file: '/music/secret.flac')]);
    expect('${setup.sound.address}', contains(_token));
    expect('${setup.sound}', 'PlayingSound(#${setup.sound.id}, item 1)');
    setup.player.fail('cannot open ${setup.sound.address}');
    setup.player.moveTo(1);
    expect('${setup.sound}', isNot(contains('secret')));
    expect(setup.logged, isNotEmpty);
    expect(setup.logged.join(), isNot(contains(_token)));
  });
}

void main() {
  group('the address', _addresses);
  group('a jump of the position', _jumps);
  group('secrecy', _secrecy);
}
