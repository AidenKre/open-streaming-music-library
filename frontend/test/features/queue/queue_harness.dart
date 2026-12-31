import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart' show SqliteException;
import 'package:frontend/database/database.dart'
    show AlbumsCompanion, TrackmetadataCompanion;
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/queue_order_manager.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/queue_facts_repository.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart';

import '../../helpers/library_harness.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/queue_fixtures.dart';
import '../../helpers/server_binding.dart';
import '../../repositories/catalog_seed.dart';

/// The product's reads of a queue. Those of its rows can be held up or fail.
class SteeredQueueFacts extends QueueFactsRepository {
  SteeredQueueFacts(super.db, super.queue) : super(quietTime: Duration.zero);

  /// What the answers wait for that are asked for while this is set.
  Completer<void>? gate;

  bool isFailing = false;

  /// How many times rows were asked for, not counting what a change of the
  /// library has read again.
  int asked = 0;

  @override
  Stream<QueueStretch?> watchStretch(
    int sessionId,
    StretchSpan Function() span,
  ) {
    asked++;
    final held = gate;
    return super.watchStretch(sessionId, span).asyncMap((stretch) async {
      await held?.future;
      if (isFailing) throw SqliteException(10, 'disk I/O error');
      return stretch;
    });
  }
}

/// The queue in its places over a stored queue of the tracks 'Song 1', 'Song
/// 2' and so on, whose ids sort the other way round. Each takes a minute.
class QueueHarness extends LibraryHarness {
  QueueHarness._(this._songs) : super(offline: false);

  /// A library of [songs] tracks, and no queue. Song 1 is by Ann (4) on her
  /// album Air (9), the others by Bo (3) on Cove (8).
  static Future<QueueHarness> create({int songs = 20}) async {
    final harness = QueueHarness._(songs);
    await harness.start();
    harness.container.listen(queuePlayerProvider, (_, _) {});
    return harness;
  }

  final int _songs;
  late final queue = QueueRepository(db);
  late final facts = SteeredQueueFacts(db, queue);
  final _views = <QueuePlacement, ProviderSubscription<QueueState>>{};
  late int sessionId;

  @override
  List<Override> get overrides => [
    queueRepositoryProvider.overrideWithValue(queue),
    queueFactsRepositoryProvider.overrideWithValue(facts),
  ];

  static String uuidOf(int song) => 'u${999 - song}';

  @override
  Future<void> seed(CatalogSeed seed) async {
    await seedTestBinding(db);
    await seedLibrary(db, [
      for (var song = 1; song <= _songs; song++)
        SeedTrack(
          uuid: uuidOf(song),
          title: 'Song $song',
          artistId: song == 1 ? 4 : 3,
          artist: song == 1 ? 'Ann' : 'Bo',
          albumId: song == 1 ? 9 : 8,
          album: song == 1 ? 'Air' : 'Cove',
        ),
    ]);
    // An older queue, so that an entry's id is not its place in the next one.
    await queue.createSessionFromExplicitList(
      sourceType: 'search',
      trackUuids: [uuidOf(3), uuidOf(2), uuidOf(1)],
    );
  }

  /// Plays a new queue of [songs], or of the whole library, which stands on
  /// the song [at], with the songs [added] by hand behind it.
  Future<void> play({
    required int at,
    List<int>? songs,
    List<int> added = const [],
    String source = 'library',
    int? artistId,
    int? albumId,
  }) async {
    final all = songs ?? [for (var song = 1; song <= _songs; song++) song];
    sessionId = await queue.createSessionFromExplicitList(
      sourceType: source,
      sourceArtistId: artistId,
      sourceAlbumId: albumId,
      trackUuids: [for (final song in all) uuidOf(song)],
      currentIndex: all.indexOf(at),
    );
    final current = (await order())[all.indexOf(at)];
    if (added.isNotEmpty) await _add(added, current);
    await moveTo(current);
  }

  Future<List<int>> _add(List<int> songs, int current) async {
    final added = await QueueOrderManager(queue).addEntries(
      sessionId,
      (_) => queue.appendManualItems(sessionId, [
        for (final song in songs) uuidOf(song),
      ]),
      playingItemId: () => current,
      isShuffleOn: false,
    );
    return added!;
  }

  /// Adds [songs] by hand behind the current track, and gives their entries.
  Future<List<int>> add(List<int> songs) async {
    final current = player.state.queue.currentItemId!;
    final added = await _add(songs, current);
    await moveTo(current);
    return added;
  }

  Future<void> remove(int entryId) async {
    await queue.removeItem(sessionId, entryId);
    await moveTo(player.state.queue.currentItemId!);
  }

  Future<void> reorder(List<int> entryIds) async {
    await queue.replacePlayOrder(sessionId, entryIds);
    await moveTo(player.state.queue.currentItemId!);
  }

  /// The entries in play order.
  Future<List<int>> order() => queue.itemIdsInPlayOrder(sessionId);

  /// The player stands on the entry [entryId] of the stored queue.
  Future<void> moveTo(int entryId) async {
    final ids = await order();
    player.report(
      player.state.copyWith(
        queue: player.state.queue.copyWith(
          sessionId: sessionId,
          currentItemId: entryId,
          currentPlayPosition: ids.indexOf(entryId),
          totalCount: ids.length,
        ),
      ),
    );
  }

  Future<void> writeTitle(int song, String title) =>
      writeMetadata(uuidOf(song), TrackmetadataCompanion(title: Value(title)));

  /// A sync makes the album [id] the singles of its artist.
  Future<void> makeSingles(int id) =>
      (db.update(db.albums)..where((album) => album.id.equals(id))).write(
        const AlbumsCompanion(isSingleGrouping: Value(true)),
      );

  /// Nothing plays any more.
  void stop() => player.report(const AudioState());

  QueueState listen([QueuePlacement placement = QueuePlacement.tab]) =>
      (_views[placement] ??= container.listen(
        queueStateProvider(placement),
        (_, _) {},
      )).read();

  void leave(QueuePlacement placement) => _views.remove(placement)!.close();

  bool isAlive(QueuePlacement placement) =>
      container.exists(queueStateProvider(placement));

  Future<QueueState> shows(
    bool Function(QueueState state) matches, {
    QueuePlacement placement = QueuePlacement.tab,
  }) {
    listen(placement);
    return firstState(
      queueStateProvider(placement),
      matches,
      describe: (state) => state == null ? 'nothing' : state.described,
    );
  }

  /// The state once its rows and what is after them have been read.
  Future<QueueState> showsRead([
    QueuePlacement placement = QueuePlacement.tab,
  ]) => shows(
    (state) =>
        state.status == const ReadyStatus() &&
        (state.queuedCount == 0 || state.headingTexts.isNotEmpty),
    placement: placement,
  );

  QueueCommands commands([QueuePlacement placement = QueuePlacement.tab]) =>
      container.read(queueCommandsProvider(placement));
}

extension QueueStateReading on QueueState {
  List<int> get entryIds => [for (final row in rows) row.entryId];

  List<String> get titles => [for (final row in rows) row.title];

  /// The first and the last title, and how many rows there are.
  (String, String, int) get stretch =>
      (rows.first.title, rows.last.title, rows.length);

  QueueRow row(String title) => rows.singleWhere((row) => row.title == title);

  /// The titles of the rows marked as the next one.
  List<String> get nextTitles => [
    for (final row in rows)
      if (row.isNext) row.title,
  ];

  /// The title of the row the list stands at, with the offset.
  (String, double)? get top => switch (place) {
    QueuePlace(:final index, :final offset) => (rows[index].title, offset),
    null => null,
  };

  /// Each heading with the title of the row it stands above.
  List<(String, String)> get headingTexts => [
    for (final row in rows)
      if (row.heading case final heading?) (heading, row.title),
  ];

  String get described =>
      '$status, before $beforeStatus, after $afterStatus, $titles, top $top, '
      'headings $headingTexts, count $queuedCount in $queuedLength';
}
