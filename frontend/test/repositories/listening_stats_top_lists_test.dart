// What a load of the statistics reads for its top lists and its totals.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';
import '../helpers/test_zones.dart';
import 'catalog_seed.dart';

final _now = utcMs(2026, 6, 1);

late AppDatabase _db;
late SelectRecorder _recorder;

Future<ListeningStats> _load() => ListeningStatsRepository(
  _db,
  BrowseRepository(_db),
  offsetAt: fixedZone(Duration.zero),
).load(const LocalAllTimeRange(), 1 << 40, _now);

/// Four tracks, each with an artist and an album of its own. The names run
/// against the ids; 2 and 3 tie, and the fourth of the ranking is 1.
Future<void> _seedFour() async {
  final seed = CatalogSeed(_db);
  for (final (id, name, seconds) in [
    (1, 'Ash', 40.0),
    (2, 'Birch', 60.0),
    (3, 'Cedar', 60.0),
    (4, 'Date', 90.0),
  ]) {
    await seed.artist(id, name);
    await seed.album(id, artistId: id, name: name);
    await seed.track('t-$id', artistId: id, albumId: id);
    await seed.listen(utcMs(2026, 5, 1), seconds, track: 't-$id');
  }
}

void _topListTests() {
  test('a load reads the three leading tracks, artists and albums and no '
      'more', () async {
    await _seedFour();

    final stats = await _load();

    expect(
      [for (final e in stats.topTracks) e.entity.uuidId],
      ['t-4', 't-2', 't-3'],
    );
    expect([for (final e in stats.topArtists) e.entity.id], [4, 2, 3]);
    expect([for (final e in stats.topAlbums) e.entity.id], [4, 2, 3]);
  });
}

void _totalsTests() {
  test(
    'the totals are read from the history alone, not from the library',
    () async {
      await _seedFour();
      _recorder.reset();

      final stats = await _load();

      expect(stats.totals.listeningSeconds, 250);
      final totals = _recorder.statements.singleWhere(
        (statement) => statement.sql.contains('AS earliest'),
      );
      expect(totals.sql, isNot(matches(r'\b(tracks|trackmetadata)\b')));
    },
  );
}

void main() {
  setUp(() {
    _recorder = SelectRecorder(capture: true);
    _db = testDatabase(interceptor: _recorder);
  });

  _topListTests();
  _totalsTests();
}
