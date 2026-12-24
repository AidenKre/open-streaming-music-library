import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:just_audio/just_audio.dart' as ja;

import '../helpers/follow_stream.dart';
import '../helpers/server_binding.dart' show SettablePermit;

const _token = 'media-token-A';

/// The plugin's player: it holds a playlist and reports each change of its
/// index.
class _Player extends Fake implements ja.AudioPlayer {
  final _indices = StreamController<int?>.broadcast(sync: true);
  final _positions = StreamController<Duration>.broadcast(sync: true);
  final _jumps = StreamController<ja.PositionDiscontinuity>.broadcast(
    sync: true,
  );
  final _errors = StreamController<ja.PlayerException>.broadcast(sync: true);

  @override
  int? currentIndex;
  @override
  Duration position = Duration.zero;
  @override
  Duration? get duration => null;
  @override
  double get speed => 1;
  @override
  bool get playing => false;
  @override
  ja.ProcessingState get processingState => ja.ProcessingState.ready;

  @override
  Stream<int?> get currentIndexStream => _indices.stream;
  @override
  Stream<Duration> get positionStream => _positions.stream;
  @override
  Stream<ja.PositionDiscontinuity> get positionDiscontinuityStream =>
      _jumps.stream;
  @override
  Stream<ja.PlayerException> get errorStream => _errors.stream;
  @override
  Stream<ja.PlayerState> get playerStateStream => const Stream.empty();

  void moveTo(int? index) {
    if (index == currentIndex) return;
    currentIndex = index;
    _indices.add(index);
  }

  void tick(Duration at) => _positions.add(position = at);

  /// It reaches the end of its item and plays on at the item at [index].
  void playOnAt(int index) {
    final before = currentIndex;
    moveTo(index);
    _jumps.add(
      ja.PositionDiscontinuity(
        ja.PositionDiscontinuityReason.autoAdvance,
        ja.PlaybackEvent(currentIndex: before),
        ja.PlaybackEvent(currentIndex: index),
      ),
    );
  }

  void fail(String message) =>
      _errors.add(ja.PlayerException(1, message, currentIndex));

  @override
  Future<Duration?> setAudioSources(
    List<ja.AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ja.ShuffleOrder? shuffleOrder,
  }) async {
    position = initialPosition ?? Duration.zero;
    moveTo(initialIndex);
    return null;
  }

  @override
  Future<void> insertAudioSource(int index, ja.AudioSource source) async {
    if (index <= currentIndex!) moveTo(currentIndex! + 1);
  }

  @override
  Future<void> removeAudioSourceAt(int index) async {
    if (index < currentIndex!) moveTo(currentIndex! - 1);
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    this.position = position ?? Duration.zero;
    if (index != null) moveTo(index);
  }

  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}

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

  final player = _Player();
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
    'a restart by repeat one': (setup) async => setup.player.playOnAt(0),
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
