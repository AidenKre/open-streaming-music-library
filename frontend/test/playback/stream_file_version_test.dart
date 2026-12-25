// Which file of a track the engine's streams are of (`v` in their address).
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:just_audio/just_audio.dart' as ja;

import '../helpers/resting_audio_plugin.dart';
import '../helpers/server_binding.dart' show SettablePermit;

void main() {
  _refreshTests();
  _tokenTests();
}

void _refreshTests() {
  test('a stream ahead of a replaced file is loaded anew in its place, and '
      'nothing else', () async {
    final (:engine, :plugin) = await _loaded([
      _entry(1, version: 1),
      _entry(2, version: 1),
      _entry(3, version: 1, filePath: '/dl/3'),
      _entry(4, version: null),
    ]);
    expect(plugin.versions, ['1', '1', null, null]);
    final stored = [
      _entry(1, version: 2),
      _entry(2, version: 2),
      _entry(3, version: 2, filePath: '/dl/3'),
      _entry(4, version: 2),
    ];
    expect(
      [for (final entry in stored) engine.streamsOldFileOf(entry)],
      [true, true, false, false],
    );

    await engine.refreshLoadedSourcesForAvailabilityChanges(stored);
    await pumpEventQueue();

    expect(plugin.calls, ['remove 1', 'insert 1']);
    expect(plugin.versions, ['1', '2', null, null]);
    expect(engine.streamsOldFileOf(stored[1]), isFalse);
    // The playing one is the player's own to load: it knows the place.
    expect(engine.streamsOldFileOf(stored[0]), isTrue);

    await engine.refreshLoadedSourcesForAvailabilityChanges([
      _entry(2, version: 1),
    ]);
    await pumpEventQueue();
    expect(plugin.versions, ['1', '2', null, null]);
  });

  test('a stream in place of a download stays a stream', () async {
    final (:engine, :plugin) = await _loaded([
      _entry(1, version: 1, filePath: '/dl/1'),
      _entry(2, version: 1),
    ], kind: PlaybackSourceKind.remote);
    await engine.seekToItem(2);
    await pumpEventQueue();
    plugin.calls.clear();

    await engine.refreshLoadedSourcesForAvailabilityChanges([
      _entry(1, version: 2, filePath: '/dl/1'),
    ]);
    await pumpEventQueue();

    expect(plugin.versions, ['2', '1']);
    expect(engine.sourceKindOf(1), PlaybackSourceKind.remote);
  });
}

void _tokenTests() {
  test('an address that only loses its token still names the file it was '
      'made for', () async {
    final (:engine, :plugin) = await _loaded([
      _entry(1, version: 1),
      _entry(2, version: 1),
    ]);
    await engine.refreshLoadedSourcesForAvailabilityChanges([
      _entry(1, version: 2),
    ]);

    await engine.releaseRemoteSources(includeCurrent: true);
    await pumpEventQueue();

    expect(plugin.tokens, [null, null]);
    expect(plugin.versions, ['1', '1']);
    expect(engine.streamsOldFileOf(_entry(1, version: 2)), isTrue);
  });

  test('an address that only gets its token still names the file it was made '
      'for', () async {
    final permit = SettablePermit(allow: false);
    final (:engine, :plugin) = await _loaded([
      _entry(1, version: 1),
      _entry(2, version: 1),
    ], permit: permit);
    expect(plugin.tokens, [null, null]);
    engine.replaceLoadedEntriesMetadata([
      _entry(1, version: 2),
      _entry(2, version: 2),
    ]);

    permit.allow = true;
    await engine.refreshWithheldMediaTokens();
    await pumpEventQueue();

    expect(plugin.tokens, ['t', 't']);
    expect(plugin.versions, ['1', '1']);
    expect(engine.streamsOldFileOf(_entry(1, version: 2)), isTrue);
  });

  test('a load that waits for its token names the file it was asked '
      'for', () async {
    final permit = SettablePermit(allow: false);
    final (:engine, :plugin) = await _loaded([
      _entry(1, version: 1),
    ], permit: permit);

    final seeded = engine.setSeed([_entry(1, version: 1)], currentItemId: 1);
    engine.replaceLoadedEntriesMetadata([_entry(1, version: 2)]);
    permit.allow = true;
    await seeded;
    await pumpEventQueue();

    expect(plugin.tokens, ['t']);
    expect(plugin.versions, ['1']);
    expect(engine.streamsOldFileOf(_entry(1, version: 2)), isTrue);
  });
}

QueuePlaybackEntry _entry(int id, {required int? version, String? filePath}) =>
    QueuePlaybackEntry(
      itemId: id,
      queueType: QueueItemTypes.main,
      canonicalPosition: id,
      playPosition: id,
      uuidId: 'u$id',
      filePath: filePath,
      fileVersion: version,
    );

/// An engine with [entries] loaded and standing on the first one.
Future<({JustAudioEngine engine, _Plugin plugin})> _loaded(
  List<QueuePlaybackEntry> entries, {
  PlaybackSourceKind? kind,
  SettablePermit? permit,
}) async {
  final plugin = _Plugin();
  final engine = JustAudioEngine(
    plugin,
    streamBaseUrl: 'http://server:1',
    streamMediaToken: 't',
    mediaTokenPermit: permit ?? SettablePermit(allow: true),
  );
  addTearDown(engine.dispose);
  await engine.setSeed(entries, currentItemId: 1, currentSourceKind: kind);
  await pumpEventQueue();
  plugin.calls.clear();
  return (engine: engine, plugin: plugin);
}

/// The plugin's player: it keeps the list it is given.
class _Plugin extends RestingAudioPlugin {
  var _sources = <ja.AudioSource>[];
  final _indices = StreamController<int?>.broadcast();

  /// What was done to the list, oldest first.
  final calls = <String>[];

  List<String?> get versions => _parameters('v');
  List<String?> get tokens => _parameters('access_token');
  List<String?> _parameters(String name) => [
    for (final source in _sources)
      (source as ja.UriAudioSource).uri.queryParameters[name],
  ];

  @override
  int? currentIndex;

  @override
  Future<Duration?> setAudioSources(
    List<ja.AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ja.ShuffleOrder? shuffleOrder,
  }) async {
    _sources = [...audioSources];
    currentIndex = initialIndex;
    return null;
  }

  @override
  Future<void> removeAudioSourceAt(int index) async {
    calls.add('remove $index');
    _sources.removeAt(index);
  }

  @override
  Future<void> insertAudioSource(int index, ja.AudioSource source) async {
    calls.add('insert $index');
    _sources.insert(index, source);
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    calls.add('seek');
    if (index != null && index != currentIndex) {
      _indices.add(currentIndex = index);
    }
  }

  @override
  Stream<int?> get currentIndexStream => _indices.stream;
  @override
  Future<void> dispose() => _indices.close();
}
