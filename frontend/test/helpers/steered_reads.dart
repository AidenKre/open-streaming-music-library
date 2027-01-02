import 'package:drift/native.dart' show SqliteException;
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/recently_added_item.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/browse_repository.dart';

/// The product's reads of the library, which a test can hold up or have fail.
/// A read takes the gate that is set when it starts.
class SteeredReads extends BrowseRepository {
  SteeredReads(super.db) : _library = BrowseRepository(db);

  final BrowseRepository _library;

  /// What every read of tracks waits for before it gives anything.
  Future<void>? tracksGate;

  /// Whether reads of tracks fail.
  bool areTracksFailing = false;

  /// What every row of one track waits for, also the one after a change of the
  /// library.
  Future<void>? trackGate;

  /// Whether reads of an album's facts fail.
  bool isSummaryFailing = false;

  /// Whether reads of an artist fail.
  bool isArtistFailing = false;

  /// How many rows each read of an album's tracks asked for.
  final rowLimits = <int?>[];

  /// How many reads of an album's facts were started.
  int summaryReads = 0;

  /// What every read of the rows of a library list waits for.
  Future<void>? listGate;

  /// Whether reads of the rows of a library list fail, also those that an open
  /// list makes after a change of the library.
  bool areListsFailing = false;

  /// What every read of the tracks of a scope waits for.
  Future<void>? membersGate;

  /// Whether reads of the tracks of a scope fail.
  bool areMembersFailing = false;

  /// What every followed read of picked items waits for before it gives
  /// anything.
  Future<void>? pickedGate;

  /// Whether the followed reads of picked items fail, also those that an open
  /// one makes after a change of the library.
  bool arePicksFailing = false;

  /// How many answers the followed reads of picked items gave, failures too.
  int pickAnswers = 0;

  /// How many picks of items are followed now.
  int openPicks = 0;

  /// What every read of tracks by their ids waits for. A watch on them does
  /// not: it reads in a transaction, which would hold up every other read.
  Future<void>? tracksByIdGate;

  /// Whether reads of tracks by their ids fail.
  bool areTracksByIdFailing = false;

  /// The ids of every such read, oldest first.
  final tracksByIdReads = <List<String>>[];

  /// How many reads of the rows of a library list were started.
  int listReads = 0;

  /// How many lists of rows are watched now.
  int openLists = 0;

  /// What a read of the number of rows of a library list waits for, when
  /// [isCountHeld] says so.
  Future<void>? countsGate;

  /// Whether a read of a number waits for [countsGate].
  bool Function(ListQuery query) isCountHeld = (_) => true;

  /// Whether the number of rows of a list cannot be read.
  bool Function(ListQuery query) isCountFailing = (_) => false;

  /// What every read of the facts of artists waits for.
  Future<void>? factsGate;

  /// The artists each read of facts asked for, without those that asked for
  /// none.
  final factReads = <Set<int>>[];

  /// How many lists of tracks are watched by their uuids now.
  int openUuidWatches = 0;

  @override
  Stream<List<TrackUI>> watchTracksByUuids(List<String> uuids) async* {
    openUuidWatches++;
    try {
      yield* _library.watchTracksByUuids(uuids);
    } finally {
      openUuidWatches--;
    }
  }

  @override
  Stream<List<TrackUI>> watchTracks({
    AlbumScope? album,
    int? limit,
    bool downloadedOnly = false,
  }) async* {
    rowLimits.add(limit);
    await tracksGate;
    if (areTracksFailing) throw _diskError();
    yield* super.watchTracks(
      album: album,
      limit: limit,
      downloadedOnly: downloadedOnly,
    );
  }

  @override
  Stream<TrackUI?> watchTrack(String uuidId) =>
      super.watchTrack(uuidId).asyncMap((track) async {
        await trackGate;
        return track;
      });

  @override
  Stream<AlbumSummary?> watchAlbumSummary(
    AlbumScope album, {
    required bool downloadedArtFirst,
  }) {
    summaryReads++;
    return isSummaryFailing
        ? Stream.error(_diskError())
        : super.watchAlbumSummary(
            album,
            downloadedArtFirst: downloadedArtFirst,
          );
  }

  @override
  Stream<ArtistUI?> watchArtist(int id, {required bool downloadedArtFirst}) =>
      isArtistFailing
      ? Stream.error(_diskError())
      : super.watchArtist(id, downloadedArtFirst: downloadedArtFirst);

  @override
  Stream<List<ArtistUI>> watchArtistRows(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) => _listRows(super.watchArtistRows(query, limit: limit, offset: offset));

  @override
  Stream<List<AlbumUI>> watchAlbumRows(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) => _listRows(super.watchAlbumRows(query, limit: limit, offset: offset));

  @override
  Stream<List<TrackUI>> watchTrackRows(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) => _listRows(super.watchTrackRows(query, limit: limit, offset: offset));

  @override
  Stream<List<RecentlyAddedItem>> watchRecentlyAdded(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) {
    final rows = super.watchRecentlyAdded(query, limit: limit, offset: offset);
    return switch (query.kind) {
      MediaKind.artists || MediaKind.albums => _listRows(rows),
      // These come through [watchTrackRows].
      MediaKind.singles || MediaKind.tracks => rows,
    };
  }

  Stream<List<T>> _listRows<T>(Stream<List<T>> rows) async* {
    listReads++;
    openLists++;
    try {
      await listGate;
      if (areListsFailing) throw _diskError();
      yield* rows.map((rows) => areListsFailing ? throw _diskError() : rows);
    } finally {
      openLists--;
    }
  }

  @override
  Future<List<TrackUI>> getTracksForScope(
    LibraryScope scope, {
    required bool offline,
  }) async {
    await membersGate;
    if (areMembersFailing) throw _diskError();
    return super.getTracksForScope(scope, offline: offline);
  }

  @override
  Stream<PickedTracks> watchPickedTracks(PickedIds picked) async* {
    openPicks++;
    try {
      await pickedGate;
      yield* super.watchPickedTracks(picked).map((read) {
        pickAnswers++;
        return arePicksFailing ? throw _diskError() : read;
      });
    } finally {
      openPicks--;
    }
  }

  @override
  Future<PickedTracks> getPickedTracks(PickedIds picked) async {
    await membersGate;
    if (areMembersFailing) throw _diskError();
    return super.getPickedTracks(picked);
  }

  @override
  Future<List<TrackUI>> getTracksByUuids(List<String> uuids) async {
    tracksByIdReads.add(uuids);
    await tracksByIdGate;
    if (areTracksByIdFailing) throw _diskError();
    return super.getTracksByUuids(uuids);
  }

  @override
  Stream<int> watchCount(ListQuery query) async* {
    if (isCountHeld(query)) await countsGate;
    if (isCountFailing(query)) throw _diskError();
    yield* super.watchCount(query);
  }

  @override
  Stream<Map<int, ArtistFacts>> watchArtistFacts(
    Iterable<int> artistIds, {
    bool downloadedOnly = false,
  }) async* {
    final asked = artistIds.toSet();
    if (asked.isNotEmpty) factReads.add(asked);
    await factsGate;
    yield* super.watchArtistFacts(asked, downloadedOnly: downloadedOnly);
  }
}

/// An exception, as every error of the database is: Riverpod reads again by
/// itself after one, and not after an [Error].
SqliteException _diskError() => SqliteException(10, 'disk I/O error');
