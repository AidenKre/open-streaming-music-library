// Whether a list of artists or albums has a track is answered without reading
// their tracks. The library is described at `seedPlayableLibrary`; expected
// answers are written out by hand.
import 'dart:async';

import 'package:drift/drift.dart' show QueryExecutor, Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/repositories/playable_list_repository.dart';

import '../helpers/fake_clock.dart';
import '../helpers/query_probes.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import 'playable_library.dart';

late _ResultRecorder _reads;
late AppDatabase _db;
late ProviderContainer _container;

void main() {
  setUp(() {
    _reads = _ResultRecorder();
    _db = testDatabase(interceptor: _reads);
    _container = testContainer(db: _db, clock: FakeClock());
  });

  _answerTests();
}

/// Keeps every value the SELECTs gave, too.
class _ResultRecorder extends SelectRecorder {
  _ResultRecorder() : super(capture: true);

  final values = <Object?>{};

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await super.runSelect(executor, statement, args);
    for (final row in rows) {
      values.addAll(row.values);
    }
    return rows;
  }
}

typedef _Capture = FutureOr<PlayableList> Function();

/// The lists of artists hold 2 and 3, those of albums 10 and 30.
final _artistLists = <String, _Capture>{
  'recent artists': () =>
      captureRecents(_container, kinds: [MediaKind.artists]),
  'ranked artists': () => captureRanking(_container, RankingKind.artists),
};
final _albumLists = <String, _Capture>{
  'recent albums': () => captureRecents(_container, kinds: [MediaKind.albums]),
  'ranked albums': () => captureRanking(_container, RankingKind.albums),
};

/// Expects that [capture]'s list has [answer] to play, and that no statement
/// gave one of the library's tracks or put tracks in order.
Future<void> _expectAnswer(_Capture capture, TracksInList answer) async {
  final list = await capture();
  _reads
    ..reset()
    ..values.clear();
  final repository = _container.read(playableListRepositoryProvider);
  expect(await repository.watchTracksIn(list).first, answer);
  expect(_reads.values.intersection({...'abcdefgh'.split('')}), isEmpty);
  expect(
    _reads.countMatching(
      (sql) => sql.contains('ORDER BY') && sql.contains('track_number'),
    ),
    0,
  );
}

void _answerTests() {
  group('no track is read or sorted to answer for', () {
    for (final MapEntry(key: name, value: capture) in {
      ..._artistLists,
      ..._albumLists,
    }.entries) {
      test('$name with nothing on the device', () async {
        await seedPlayableTaps(await seedPlayableLibrary(_db));
        await _expectAnswer(capture, (any: true, downloaded: false));
      });
    }

    // `f`, the one download, is now a guest on album 30: artist 2 plays it
    // and the album of artist 3 does not.
    for (final (lists, downloaded) in [
      (_artistLists, true),
      (_albumLists, false),
    ]) {
      for (final MapEntry(key: name, value: capture) in lists.entries) {
        test("$name with a download on another artist's album", () async {
          await seedPlayableTaps(
            await seedPlayableLibrary(_db, downloaded: {'f'}),
          );
          await (_db.update(_db.trackmetadata)
                ..where((t) => t.uuidId.equals('f')))
              .write(const TrackmetadataCompanion(artistId: Value(2)));
          await _expectAnswer(capture, (any: true, downloaded: downloaded));
        });
      }
    }

    test('recent downloaded albums with no download of their own '
        'artist', () async {
      await seedPlayableTaps(await seedPlayableLibrary(_db, downloaded: {'b'}));
      await (_db.update(_db.trackmetadata)..where((t) => t.uuidId.equals('b')))
          .write(const TrackmetadataCompanion(artistId: Value(2)));
      await _expectAnswer(
        () => captureRecents(
          _container,
          kinds: [MediaKind.albums],
          downloadedOnly: true,
        ),
        (any: false, downloaded: false),
      );
    });
  });
}
