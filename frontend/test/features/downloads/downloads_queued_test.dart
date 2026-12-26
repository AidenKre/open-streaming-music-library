import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/services/download/download_queue.dart';

import 'downloads_harness.dart';

List<String> _queued(DownloadsState state) => [
  for (final row in state.queued) describeQueued(row),
];

void main() {
  _groupTests();
  _blankAlbumTests();
  _changeTests();
  _sizeTests();
  _qualityTests();
  _mixedQualityTests();
  _everyStepTests();
}

void _groupTests() {
  test('the waiting tracks of two albums that take turns are two rows, each at '
      'its first track, and a track alone or without an album title is its '
      'own row', () async {
    final h = await DownloadsHarness.create();
    h.downloads.put([
      ofMoth('m5'),
      ofMoth('m4', status: const Active()),
      job('s2', albumId: 12),
      ofAir('a3'),
      ofMoth('m3'),
      // Another album of the same name.
      job('o1', albumId: 8, album: 'Moth'),
      job('s1', albumId: 12),
      ofAir('a2'),
      job('n2'),
      ofMoth('m2'),
      job('n1'),
      ofMoth('m1', status: failed),
    ]);
    final state = await h.open();
    expect(_queued(state), ['Moth 3', 's2', 'Air 2', 'o1', 's1', 'n2', 'n1']);
    expect((state.activeCount, state.queuedCount), (1, 10));
  });

  test('the row of an album has the first cover there is, and how many tracks '
      'the library has of it, null while that is not known', () async {
    final h = await DownloadsHarness.create();
    h.downloads.put([
      ofMoth('m2'),
      job('m1', albumId: 9, album: 'Moth', cover: 31),
      job('x2', albumId: 77, album: 'New'),
      job('x1', albumId: 77, album: 'New'),
    ]);
    expect((await h.open()).queued, const [
      QueuedAlbumRow(
        albumId: 9,
        title: 'Moth',
        coverArtId: 31,
        queuedCount: 2,
        trackCount: 5,
        quality: '192 kbps',
        unplayableCodec: null,
        expectedBytes: null,
      ),
      QueuedAlbumRow(
        albumId: 77,
        title: 'New',
        coverArtId: null,
        queuedCount: 2,
        trackCount: null,
        quality: '192 kbps',
        unplayableCodec: null,
        expectedBytes: null,
      ),
    ]);
  });
}

void _blankAlbumTests() {
  test(
    'waiting singles whose album is only spaces are a row each, not an album '
    'with a blank title',
    () async {
      final h = await DownloadsHarness.create();
      h.downloads.put([
        job('s2', albumId: 12, album: '  '),
        job('s1', albumId: 12, album: '  '),
        job('s3', albumId: 12),
      ]);
      expect(_queued(await h.open()), ['s2', 's1', 's3']);
    },
  );
}

void _changeTests() {
  test('a track that starts leaves the row of its album, the last one left is '
      'a track again, and one that has to wait again comes back', () async {
    final h = await DownloadsHarness.create();
    await h.open();
    for (final (started, queued, counts) in const [
      (<String>{}, ['Moth 3'], (0, 3)),
      ({'m3'}, ['Moth 2'], (1, 2)),
      ({'m3', 'm2'}, ['m1'], (2, 1)),
      ({'m3', 'm2', 'm1'}, <String>[], (3, 0)),
      ({'m2'}, ['Moth 2'], (1, 2)),
    ]) {
      h.downloads.put([
        for (final id in const ['m3', 'm2', 'm1'])
          ofMoth(
            id,
            status: started.contains(id) ? const Active() : const Queued(),
          ),
      ]);
      await h.container.pump();
      expect(_queued(h.state), queued);
      expect((h.state.activeCount, h.state.queuedCount), counts);
      expect({for (final row in h.state.active) row.id}, started);
    }
  });
}

void _sizeTests() {
  test('the size of the row of an album is that of all its waiting tracks, '
      'each in its own quality, and null while one is not known', () async {
    final h = await DownloadsHarness.create();
    await h.open();
    DownloadJob track(String id, {double? seconds, bool isOriginal = false}) =>
        job(
          id,
          albumId: 9,
          album: 'Moth',
          seconds: seconds,
          masterBytes: isOriginal ? 9000000 : null,
          quality: isOriginal ? 'original' : '192',
        );
    // One that already downloads adds nothing, known or not.
    final active = ofMoth('m4', status: const Active());
    final known = [
      active,
      track('m3', seconds: 200),
      track('m2', isOriginal: true),
    ];
    for (final (jobs, bytes) in [
      (known, 13800000),
      ([...known, track('m1')], null),
      ([track('m1'), ...known], null),
      ([...known, track('m1', seconds: 100)], 16200000),
    ]) {
      h.downloads.put(jobs);
      await h.container.pump();
      expect(h.state.queued.single.expectedBytes, bytes);
    }
  });
}

void _qualityTests() {
  test('the row of an album has the quality that all its waiting tracks have, '
      'and each codec that does not play here once', () async {
    final h = await DownloadsHarness.create();
    await h.open();
    for (final (tracks, quality, codec) in const [
      ([('original', null), ('original', null)], 'Original', null),
      ([('320', 'ALAC'), ('320', 'ALAC')], '320 kbps', 'ALAC'),
      (
        [('320', 'APE'), ('320', null), ('320', 'ALAC'), ('320', 'APE')],
        '320 kbps',
        'APE or ALAC',
      ),
    ]) {
      h.downloads.put([
        // One that already downloads is not in the row.
        ofMoth('m9', status: const Active()),
        for (final (index, (quality, codec)) in tracks.indexed)
          job(
            'm${8 - index}',
            albumId: 9,
            album: 'Moth',
            quality: quality,
            unsupportedCodec: codec,
          ),
      ]);
      await h.container.pump();
      final row = h.state.queued.single as QueuedAlbumRow;
      expect((row.quality, row.unplayableCodec), (quality, codec));
    }
  });
}

void _mixedQualityTests() {
  test('the row of an album whose waiting tracks differ in quality says so, '
      'also beside a codec that does not play here', () async {
    final h = await DownloadsHarness.create();
    await h.open();
    for (final (first, second, codec) in const [
      ('original', '192', null),
      ('original', '320', 'ALAC'),
    ]) {
      h.downloads.put([
        ofMoth('m1', status: const Active()),
        job('m3', albumId: 9, album: 'Moth', quality: first),
        job(
          'm2',
          albumId: 9,
          album: 'Moth',
          quality: second,
          unsupportedCodec: codec,
        ),
      ]);
      await h.container.pump();
      final row = h.state.queued.single as QueuedAlbumRow;
      expect(
        (row.quality, row.unplayableCodec),
        ('Different qualities', codec),
      );
    }
  });
}

/// Fails unless each waiting job of [jobs] is in exactly one row of [state],
/// the rows stand where their first job does, and no album has two.
void _expectWhole(List<DownloadJob> jobs, DownloadsState state, String step) {
  final waiting = [
    for (final job in jobs)
      if (job.isQueued) job,
  ];
  final shown = <String>[];
  var last = -1;
  for (final row in state.queued) {
    final of = [
      for (final job in waiting)
        if (switch (row) {
          QueuedTrackRow(:final id) => job.uuidId == id,
          QueuedAlbumRow(:final albumId) =>
            job.track.albumId == albumId && job.track.album != null,
        })
          job.uuidId,
    ];
    if (row case QueuedAlbumRow(:final queuedCount)) {
      expect(queuedCount, of.length, reason: step);
      expect(queuedCount, greaterThan(1), reason: step);
    }
    final place = waiting.indexWhere((job) => job.uuidId == of.first);
    expect(place, greaterThan(last), reason: step);
    last = place;
    shown.addAll(of);
  }
  final alone = state.queued.whereType<QueuedTrackRow>().map((row) => row.id);
  final albumsAlone = [
    for (final job in waiting)
      if (job.track.album != null && alone.contains(job.uuidId))
        job.track.albumId,
  ];
  expect(albumsAlone.toSet().length, albumsAlone.length, reason: step);
  expect(shown..sort(), [for (final job in waiting) job.uuidId]..sort());
  expect(state.queuedCount, waiting.length, reason: step);
  expect(state.activeCount, jobs.where((job) => job.isActive).length);
  expect(state.finished.length, jobs.where((job) => job.isFailed).length);
}

void _everyStepTests() {
  test('through any run of new, started, ended and cancelled jobs each waiting '
      'track is in one row, at its place', () async {
    final h = await DownloadsHarness.create();
    await h.open();
    final random = Random(7);
    var jobs = <DownloadJob>[];
    for (var step = 0; step < 300; step++) {
      final at = jobs.isEmpty ? 0 : random.nextInt(jobs.length);
      switch (random.nextInt(jobs.length < 4 ? 1 : 5)) {
        case 0 || 1:
          final id = 'j${1000 - step}';
          jobs = [
            ...jobs,
            switch (random.nextInt(4)) {
              0 => ofMoth(id),
              1 => ofAir(id),
              2 => job(id, albumId: 12),
              _ => job(id),
            },
          ];
        case 2:
          jobs = [...jobs]..[at] = jobs[at].withStatus(const Active());
        case 3:
          jobs = [...jobs]..[at] = jobs[at].withStatus(failed);
        case _:
          jobs = [...jobs]..removeAt(at);
      }
      h.downloads.put(jobs);
      await h.container.pump();
      _expectWhole(jobs, h.state, 'step $step');
    }
  });
}
