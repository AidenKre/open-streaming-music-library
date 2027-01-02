import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/search/search_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/playback/audio_state.dart';

import '../../helpers/short_timers.dart';
import '../../repositories/catalog_seed.dart';
import 'search_harness.dart';

const _limits = {
  MediaKind.artists: 3,
  MediaKind.albums: 6,
  MediaKind.singles: 4,
  MediaKind.tracks: 5,
};

void main() {
  _limitTests();
  _orderTests();
  _groupingTests();
  _countTests();
  _rowTests();
}

/// [count] items of [kind] that only [word] finds, and in no other kind but,
/// for a single, the tracks. The names run against the ids, and the one with
/// the lowest id has the longest name, so it is the worst match.
Future<void> _seedMatches(
  CatalogSeed seed,
  MediaKind kind,
  String word,
  int count, {
  required int firstId,
}) async {
  for (var n = 0; n < count; n++) {
    final id = firstId + n;
    final name = n == 0 ? '$word a longer name' : '$word ${count - n}';
    final isAlbum = kind == MediaKind.albums;
    final isSingle = kind == MediaKind.singles;
    await seed.artist(id, kind == MediaKind.artists ? name : 'Someone');
    await seed.album(
      id,
      artistId: id,
      name: isAlbum ? name : null,
      single: !isAlbum && kind != MediaKind.tracks,
    );
    await seed.track(
      'u$id',
      title: kind == MediaKind.tracks || isSingle ? name : 'Other',
      artistId: id,
      artistName: 'Someone',
      albumId: id,
      albumName: 'Elsewhere',
      unknown: {if (isSingle) 'album'},
    );
  }
}

/// What the rows of [_seedMatches] are called, the best match first.
List<String> _bestFirst(String word, int count) => [
  for (var n = 1; n < count; n++) '$word ${count - n}',
  if (count > 0) '$word a longer name',
];

void _limitTests() {
  test(
    'a section has the best matches up to its limit and the number of all, and '
    'offers See all only when there are more',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(
        more: (seed) async {
          var firstId = 1000;
          for (final MapEntry(key: kind, value: limit) in _limits.entries) {
            for (final count in [limit, limit + 1]) {
              await _seedMatches(
                seed,
                kind,
                '${kind.name}$count',
                count,
                firstId: firstId,
              );
              firstId += 100;
            }
          }
        },
      );
      for (final MapEntry(key: kind, value: limit) in _limits.entries) {
        for (final count in [limit, limit + 1]) {
          final word = '${kind.name}$count';
          final state = await h.search(word);
          expect([
            for (final section in state.sections) section.kind,
          ], _limits.keys);
          final section = state.section(kind);
          expect([
            for (final row in section.rows) row.name,
          ], _bestFirst(word, count).take(limit));
          expect(section.count, count);
          expect(section.offersSeeAll, count > limit, reason: word);
          final others = state.sections.where(
            (other) =>
                other.kind != kind &&
                (kind != MediaKind.singles || other.kind != MediaKind.tracks),
          );
          for (final other in others) {
            expect(other.rows, isEmpty, reason: '${other.kind} for $word');
            expect(other.count, 0, reason: '${other.kind} for $word');
            expect(other.offersSeeAll, isFalse);
          }
        }
      }
    }),
  );
}

void _orderTests() {
  test(
    'the rows of a section are the first of its See all page',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(
        more: (seed) =>
            _seedMatches(seed, MediaKind.albums, 'wave', 9, firstId: 1000),
      );
      final section = (await h.search('wave')).section(MediaKind.albums);
      final page = await h.open(seeAll(MediaKind.albums, text: 'wave'));
      expect(page.names, _bestFirst('wave', 9));
      expect(section.rows, page.rows.take(6));
    }),
  );
}

void _groupingTests() {
  test(
    'an artist with more single groupings than the Albums section has rows '
    'still shows the albums',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(
        more: (seed) async {
          await seed.artist(50, 'Solo');
          for (var id = 51; id <= 57; id++) {
            await seed.album(id, artistId: 50, year: 1900 + id, single: true);
            await seed.track(
              'g$id',
              artistId: 50,
              albumId: id,
              unknown: {'album'},
            );
          }
          await seed.album(58, artistId: 50, name: 'Whole Record');
          await seed.track('g58', artistId: 50, albumId: 58);
        },
      );
      final albums = (await h.search('solo')).section(MediaKind.albums);
      expect([for (final row in albums.rows) row.name], ['Whole Record']);
      expect((albums.count, albums.offersSeeAll), (1, false));
    }),
  );
}

void _countTests() {
  test(
    'the rows do not wait for the numbers, which are unknown until they are '
    'read',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      final numbers = Completer<void>();
      h.reads.countsGate = numbers.future;
      h.listen();
      h.commands.submitSearchText('moth');
      final waiting = await h.shows(
        (state) => MediaKind.values.every(
          (kind) => state.names(kind)?.isNotEmpty ?? false,
        ),
      );
      expect(waiting.status, const ReadyStatus());
      expect(waiting.counts.values, everyElement(isNull));
      expect([
        for (final section in waiting.sections) section.offersSeeAll,
      ], everyElement(isFalse));

      numbers.complete();
      expect((await h.shows((state) => state.isRead)).counts, const {
        MediaKind.artists: 1,
        MediaKind.albums: 2,
        MediaKind.singles: 1,
        MediaKind.tracks: 4,
      });
    }),
  );

  test(
    'a number for the text before is dropped when it comes last',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      final late = Completer<void>();
      h.reads.countsGate = late.future;
      h.listen();
      h.commands.submitSearchText('moth');
      await h.shows((state) => state.status == const ReadyStatus());

      h.reads.countsGate = null;
      const counts = {
        MediaKind.artists: 1,
        MediaKind.albums: 1,
        MediaKind.singles: 0,
        MediaKind.tracks: 1,
      };
      expect((await h.search('cy')).counts, counts);
      h.states.clear();
      late.complete();
      // Read after the late numbers, so those have come by then.
      await h.retitle('z1', 'Cyan');
      await h.shows((state) => state.names(MediaKind.tracks)!.single == 'Cyan');
      expect([
        for (final state in h.states) state.counts,
      ], everyElement(counts));
    }),
  );
}

void _rowTests() {
  test(
    'a row says which letters of its name and of its artist were found: none '
    'for a track found by its album alone, nor in the words that stand for a '
    'missing title',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(
        more: (seed) async {
          await seed.artist(50, 'Track Stars');
          await seed.album(50, artistId: 50, single: true);
          await seed.track(
            't1',
            artistId: 50,
            artistName: 'Track Stars',
            albumId: 50,
            unknown: {'title', 'album'},
          );
        },
      );
      final state = await h.search('mot');
      const start = [(start: 0, end: 3)];
      for (final (kind, name, ofName, ofArtist) in [
        (MediaKind.artists, 'Moth Choir', start, const <Object>[]),
        (MediaKind.albums, 'Moth', start, const <Object>[]),
        (MediaKind.albums, 'Air', const <Object>[], start),
        (
          MediaKind.singles,
          'Little Moth',
          [(start: 7, end: 10)],
          const <Object>[],
        ),
        (MediaKind.tracks, 'Dust', const <Object>[], const <Object>[]),
        (MediaKind.tracks, 'Fog', const <Object>[], start),
      ]) {
        final row = state.row(kind, name);
        expect(row.nameMatches, ofName, reason: name);
        expect(row.artistMatches, ofArtist, reason: name);
      }
      final untitled = (await h.search(
        'track',
      )).row(MediaKind.tracks, 'Unknown track');
      expect(untitled.nameMatches, isEmpty);
      expect(untitled.artistMatches, [(start: 0, end: 5)]);
    }),
  );

  test(
    'an artist has the numbers of albums and singles once they are read, and '
    'the album whose track plays is marked',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      final gate = Completer<void>();
      h.reads.factsGate = gate.future;
      h.listen();
      h.commands.submitSearchText('bo');
      final unread = await h.shows(
        (state) => state.names(MediaKind.artists)?.isNotEmpty ?? false,
      );
      LibraryArtistRow bo(SearchState state) =>
          state.row(MediaKind.artists, 'Bo').row as LibraryArtistRow;
      expect(bo(unread).facts, isNull);
      gate.complete();
      final facts = bo(await h.shows((state) => state.isRead)).facts!;
      expect((facts.albumCount, facts.singleCount), (0, 1));

      final track = (await h.track('m2')).track;
      await h.search('moth');
      h.player.report(AudioState(playback: PlaybackSlice(currentTrack: track)));
      final playing = await h.shows(
        (state) => state.row(MediaKind.albums, 'Moth').row.isPlaying,
      );
      expect(playing.row(MediaKind.albums, 'Air').row.isPlaying, isFalse);
      expect(playing.row(MediaKind.tracks, 'Dust').row.isPlaying, isTrue);
    }),
  );
}
