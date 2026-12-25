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

  /// What every read of tracks by their ids waits for.
  Future<void>? tracksByIdGate;

  /// Whether reads of tracks by their ids fail.
  bool areTracksByIdFailing = false;

  /// How many reads of the rows of a library list were started.
  int listReads = 0;

  /// How many lists of rows are watched now.
  int openLists = 0;

  /// What every read of the number of rows of a library list waits for.
  Future<void>? countsGate;

  /// What every read of the facts of artists waits for.
  Future<void>? factsGate;

  /// The artists each read of facts asked for, without those that asked for
  /// none.
  final factReads = <Set<int>>[];

  /// What every read of tracks by their uuids waits for. A watch on them does
  /// not: it reads in a transaction, which would hold up every other read.
  Future<void>? tracksByUuidGate;

  /// Whether reads of tracks by their uuids fail.
  bool areTracksByUuidFailing = false;

  /// The uuids of every such read, oldest first.
  final tracksByUuidReads = <List<String>>[];

  /// How many lists of tracks are watched by their uuids now.
  int openUuidWatches = 0;

  @override
  Future<List<TrackUI>> getTracksByUuids(List<String> uuids) async {
    tracksByUuidReads.add(uuids);
    await tracksByUuidGate;
    if (areTracksByUuidFailing) throw _diskError();
    return super.getTracksByUuids(uuids);
  }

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
  Stream<AlbumSummary?> watchAlbumSummary(AlbumScope album) {
    summaryReads++;
    return isSummaryFailing
        ? Stream.error(_diskError())
        : super.watchAlbumSummary(album);
  }

  @override
  Stream<ArtistUI?> watchArtist(int id) =>
      isArtistFailing ? Stream.error(_diskError()) : super.watchArtist(id);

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
  Future<List<TrackUI>> getTracksByUuids(List<String> uuids) async {
    await tracksByIdGate;
    if (areTracksByIdFailing) throw _diskError();
    return super.getTracksByUuids(uuids);
  }

  @override
  Stream<int> watchCount(ListQuery query) async* {
    await countsGate;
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
