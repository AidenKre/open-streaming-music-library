import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/services/download/download_queue.dart';

import '../../helpers/download_job.dart';
import 'downloads_harness.dart';

void main() {
  _statusTests();
  _connectionTests();
  _jobRowTests();
  _failedRowTests();
  _finishedOrderTests();
  _changedTests();
  _convertedTests();
  _knownChangeTests();
  _otherCodecTests();
  _otherFileTests();
  _redownloadTests();
  _damagedTests();
  _usageTests();
  _pathTests();
}

void _statusTests() {
  test('with no job the page is ready from the first one until the last has '
      'gone, and then says that nothing is downloading', () async {
    final h = await DownloadsHarness.create();
    await h.keep('t6', changed: true);
    await h.keep('t2', damaged: true);
    final state = await h.open();
    expect(state.status, const EmptyStatus(message: 'Nothing is downloading.'));
    expect((state.changed.length, state.damaged.length), (1, 1));

    for (final status in const [
      Queued(),
      Active(),
      Completed(sizeBytes: 5),
      failed,
    ]) {
      h.downloads.put([job('a', status: status)]);
      await h.container.pump();
      expect(h.state.status, const ReadyStatus(), reason: '$status');
    }
    h.downloads.put([]);
    await h.container.pump();
    expect(
      h.state.status,
      const EmptyStatus(message: 'Nothing is downloading.'),
    );
  });

  test('that there are no downloads is said only once the device is known to '
      'have none, one that does not play included', () async {
    final h = await DownloadsHarness.create();
    const nothingRuns = EmptyStatus(message: 'Nothing is downloading.');
    expect(h.listen().status, nothingRuns, reason: 'not read yet');
    const none = EmptyStatus(message: 'No downloads yet.');
    expect((await h.open()).status, none);

    await h.keep('t2', damaged: true);
    await h.shows((state) => state.status == nothingRuns);
    await h.keep('t2');
    await h.shows(
      (state) => state.damaged.isEmpty && state.usage?.trackCount == 1,
    );
    expect(h.state.status, nothingRuns);
  });
}

void _connectionTests() {
  test('the page tells being offline from a server that gives this device '
      'nothing, and offers no download in either', () async {
    final h = await DownloadsHarness.create();
    await h.keep('t2', damaged: true);
    await h.keep('t4', changed: true);
    await h.open();
    await h.shows((it) => it.damaged.isNotEmpty && it.changed.isNotEmpty);
    h.downloads.put([trackJob('t6', status: const Failed(message: 'no'))]);

    Future<List<Object>> now() async {
      await h.container.pump();
      final state = h.state;
      final offers = {
        state.damaged.single.offersRedownload,
        state.changed.single.offersRedownload,
        (state.finished.single as FailedDownloadRow).offersTryAgain,
      };
      return [state.isOffline, state.isWaitingForServer, offers];
    }

    expect(await now(), [
      false,
      false,
      {true},
    ]);
    h.isServerBlocked = true;
    expect(await now(), [
      false,
      true,
      {false},
    ]);
    // Offline says why on its own.
    h.goOffline();
    expect(await now(), [
      true,
      false,
      {false},
    ]);
    h.isServerBlocked = false;
    expect(await now(), [
      true,
      false,
      {false},
    ]);
    h.goOnline();
    expect(await now(), [
      false,
      false,
      {true},
    ]);
  });

  test('the quality set for new downloads is shown as a person reads it, and '
      'follows the setting', () async {
    final h = await DownloadsHarness.create();
    expect((await h.open()).quality, '192 kbps');
    h.downloadQuality = 'original';
    await h.container.pump();
    expect(h.state.quality, 'Original');
  });
}

void _jobRowTests() {
  test('each job is in the list of its status, in the order of the queue, '
      'with all that is known of it', () async {
    final h = await DownloadsHarness.create();
    h.downloads.put([
      job('d', title: 'Dune', status: const Completed(sizeBytes: 4321)),
      job('c', title: null),
      job(
        'b',
        title: 'Bay',
        status: const Active(progress: 0.25),
        cover: 31,
        seconds: 200,
        masterBytes: 9000000,
        quality: '320',
        unsupportedCodec: 'ALAC',
      ),
      job(
        'a',
        title: 'Ash',
        cover: 32,
        seconds: 200,
        masterBytes: 9000000,
        quality: 'original',
      ),
    ]);
    final state = await h.open();
    expect(state.active, const [
      ActiveDownloadRow(
        id: 'b',
        title: 'Bay',
        artist: 'Ann',
        coverArtId: 31,
        quality: '320 kbps',
        unplayableCodec: 'ALAC',
        progress: 0.25,
        expectedBytes: 8000000,
      ),
    ]);
    expect(state.queued, const [
      QueuedTrackRow(
        id: 'c',
        title: 'Unknown track',
        artist: 'Ann',
        coverArtId: null,
        quality: '192 kbps',
        unplayableCodec: null,
        expectedBytes: null,
      ),
      QueuedTrackRow(
        id: 'a',
        title: 'Ash',
        artist: 'Ann',
        coverArtId: 32,
        quality: 'Original',
        unplayableCodec: null,
        expectedBytes: 9000000,
      ),
    ]);
    expect(state.finished, const [
      SavedDownloadRow(
        id: 'd',
        title: 'Dune',
        artist: 'Ann',
        coverArtId: null,
        quality: '192 kbps',
        unplayableCodec: null,
        bytes: 4321,
      ),
    ]);
  });

  test('the progress is null until some of the file has come', () async {
    final h = await DownloadsHarness.create();
    await h.open();
    for (final (progress, shown) in const [
      (0.0, null),
      (0.01, 0.01),
      (1.0, 1.0),
    ]) {
      h.downloads.put([job('a', status: Active(progress: progress))]);
      await h.container.pump();
      expect(h.state.active.single.progress, shown);
    }
  });
}

/// The row of the only failed job of [state].
FailedDownloadRow _failedRow(DownloadsState state) =>
    state.finished.whereType<FailedDownloadRow>().single;

void _failedRowTests() {
  test('a failed job shows the sentence of the server, else the general one, '
      'and never the error itself', () async {
    final h = await DownloadsHarness.create();
    h.downloads.put([job('b', status: refused), job('a', status: failed)]);
    final state = await h.open();
    expect(
      [
        for (final row in state.finished.cast<FailedDownloadRow>())
          (row.id, row.message),
      ],
      const [
        ('b', 'Downloads are turned off for your account.'),
        ('a', "Couldn't download this track."),
      ],
    );
  });

  test('a sentence of the server does not take Try again away: only its word '
      'that the failure is final does', () async {
    final h = await DownloadsHarness.create();
    const sentence = 'The disk of the server is busy.';
    h.downloads.put([
      job(
        'c',
        status: const Failed(message: 'x', serverSentence: sentence),
      ),
      job(
        'b',
        status: const Failed(
          message: 'x',
          serverSentence: sentence,
          isFinal: true,
        ),
      ),
      job('a', status: const Failed(message: 'x', isFinal: true)),
    ]);
    final state = await h.open();
    expect(
      [
        for (final row in state.finished.cast<FailedDownloadRow>())
          (row.id, row.message, row.offersTryAgain),
      ],
      const [
        ('c', sentence, true),
        ('b', sentence, false),
        ('a', "Couldn't download this track.", false),
      ],
    );
  });

  test('Try again is offered online after any failure but a refusal for good, '
      'and comes back with the connection', () async {
    final h = await DownloadsHarness.create();
    h.downloads.put([job('a', status: failed)]);
    expect(_failedRow(await h.open()).offersTryAgain, isTrue);
    for (final (lose, regain) in <(void Function(), void Function())>[
      (h.goOffline, h.goOnline),
      (() => h.isServerBlocked = true, () => h.isServerBlocked = false),
    ]) {
      lose();
      await h.container.pump();
      expect(_failedRow(h.state).offersTryAgain, isFalse);
      regain();
      await h.container.pump();
      expect(_failedRow(h.state).offersTryAgain, isTrue);
    }

    h.downloads.put([job('a', status: refused)]);
    await h.container.pump();
    expect(_failedRow(h.state).offersTryAgain, isFalse);
  });
}

void _finishedOrderTests() {
  test('of 300 downloads with 3 failed in between, the failed ones are the '
      'first of the finished, and both kinds keep the order of the '
      'queue', () async {
    final h = await DownloadsHarness.create();
    // The ids count down, so that their order is not that of the queue.
    String idAt(int index) => 'j${999 - index}';
    const failures = {40: failed, 150: refused, 299: failed};
    h.downloads.put([
      for (var i = 0; i < 300; i++)
        job(idAt(i), status: failures[i] ?? const Completed(sizeBytes: 5)),
    ]);
    final state = await h.open();
    expect(
      [for (final row in state.finished) row.id],
      [
        'j959',
        'j849',
        'j700',
        for (var i = 0; i < 300; i++)
          if (i != 40 && i != 150 && i != 299) idAt(i),
      ],
    );
  });
}

void _changedTests() {
  test('a changed download shows its audio beside that of the server, unless '
      'only its tags or its cover changed', () async {
    final h = await DownloadsHarness.create();
    await h.keep(
      't6',
      changed: true,
      quality: 'original',
      codec: 'flac',
      kbps: 900,
      bytes: 5000,
    );
    // The server says 255 of a file that has 255.7: the same audio.
    await h.keep('t5', changed: true, quality: '256', codec: 'MP3', kbps: 255);
    await h.writeMetadata(
      't5',
      const TrackmetadataCompanion(bitrateKbps: Value(255.7)),
    );
    await h.keep('t4', changed: true);
    await h.writeMetadata(
      't4',
      const TrackmetadataCompanion(
        title: Value(null),
        artist: Value(null),
        codec: Value('opus'),
        bitrateKbps: Value(95.7),
      ),
    );
    await h.keep('t3', quality: '192');
    final state = await h.open();
    expect(state.changed.toSet(), {
      const ChangedDownloadRow(
        id: 't6',
        title: 'Alder',
        artist: 'Ann',
        coverArtId: 31,
        quality: 'Original',
        change: AudioChange(
          downloadedCodec: 'FLAC',
          downloadedKbps: 900,
          downloadedBytes: 5000,
          serverCodec: 'MP3',
          serverKbps: 320,
        ),
        isRedownloading: false,
        offersRedownload: true,
      ),
      const ChangedDownloadRow(
        id: 't5',
        title: 'Birch',
        artist: 'Ann',
        coverArtId: null,
        quality: '256 kbps',
        change: TagsOrArtworkChange(),
        isRedownloading: false,
        offersRedownload: true,
      ),
      const ChangedDownloadRow(
        id: 't4',
        title: 'Unknown track',
        artist: null,
        coverArtId: null,
        quality: null,
        change: UnknownChange(),
        isRedownloading: false,
        offersRedownload: true,
      ),
    });
  });
}

void _convertedTests() {
  test('of a changed download that the server converted only the change itself '
      'is known, and of a kept original also that of its audio', () async {
    final h = await DownloadsHarness.create();
    for (final (id, quality) in const [('t6', '192'), ('t5', 'original')]) {
      await h.keep(
        id,
        changed: true,
        quality: quality,
        codec: 'aac',
        kbps: 192,
      );
      await h.writeMetadata(
        id,
        const TrackmetadataCompanion(
          codec: Value('flac'),
          bitrateKbps: Value(900),
        ),
      );
    }
    final state = await h.open();
    expect(
      {for (final row in state.changed) row.id: row.change},
      const {
        't6': UnknownChange(),
        't5': AudioChange(
          downloadedCodec: 'AAC',
          downloadedKbps: 192,
          downloadedBytes: null,
          serverCodec: 'FLAC',
          serverKbps: 900,
        ),
      },
    );
  });
}

/// The codec and bitrate of a file.
typedef _Audio = (String? codec, num? kbps);

/// What the page says of a download in [quality] that is [copy] here and
/// [server] on the server.
Future<TrackChange> _changeBetween(
  String? quality,
  _Audio copy,
  _Audio server,
) async {
  final h = await DownloadsHarness.create();
  await h.keep(
    't6',
    changed: true,
    quality: quality,
    codec: copy.$1,
    kbps: copy.$2?.toInt(),
  );
  await h.writeMetadata(
    't6',
    TrackmetadataCompanion(
      codec: Value(server.$1),
      bitrateKbps: Value(server.$2?.toDouble()),
    ),
  );
  return (await h.open()).changed.single.change;
}

void _knownChangeTests() {
  test('that only tags or artwork changed is said of a copy of the file itself '
      'whose codec and bitrate are known and still match', () async {
    const unknown = UnknownChange();
    const tags = TagsOrArtworkChange();
    for (final (String? quality, _Audio copy, _Audio server, change) in const [
      // Converted from a FLAC, of which the server then made another file.
      ('192', ('aac', 192), ('aac', 256.0), unknown),
      ('192', ('aac', 192), ('aac', 192.0), unknown),
      ('192', ('aac', 192), ('mp3', 128.0), unknown),
      (null, ('aac', 192), ('aac', 192.0), unknown),
      // The server sends its own file for a quality that is not below it.
      ('320', ('aac', 192), ('aac', 192.4), tags),
      ('320', ('mp3', 320), ('mp3', 320.0), tags),
      ('original', ('aac', 192), ('aac', 192.0), tags),
      ('original', ('flac', 900), ('flac', 900.7), tags),
      (null, ('mp3', 192), ('mp3', 192.0), tags),
      ('original', (null, 900), ('flac', 900.0), unknown),
      ('original', ('flac', null), ('flac', 900.0), unknown),
      ('original', ('flac', 900), (null, 900.0), unknown),
      ('original', ('flac', 900), ('flac', null), unknown),
    ]) {
      expect(
        await _changeBetween(quality, copy, server),
        change,
        reason: '$quality: $copy here, $server on the server',
      );
    }
  });
}

void _otherCodecTests() {
  test('that the audio changed is said of a copy in another codec also without '
      'a bitrate, but not of one that is only spelled differently', () async {
    const toMp3 = AudioChange(
      downloadedCodec: 'FLAC',
      downloadedKbps: 900,
      downloadedBytes: null,
      serverCodec: 'MP3',
      serverKbps: null,
    );
    const toFlac = AudioChange(
      downloadedCodec: 'AAC',
      downloadedKbps: null,
      downloadedBytes: null,
      serverCodec: 'FLAC',
      serverKbps: 901,
    );
    for (final (String? quality, _Audio copy, _Audio server, change) in const [
      ('original', ('flac', 900), ('mp3', null), toMp3),
      (null, ('aac', null), ('flac', 900.7), toFlac),
      // The server converts for this quality, whatever its own codec.
      ('192', ('aac', 192), ('flac', null), UnknownChange()),
      ('original', ('FLAC', 900), ('flac', null), UnknownChange()),
      ('original', ('pcm_s16le', 1411), ('wav', null), UnknownChange()),
      ('original', ('flac', 900), (' ', 320.0), UnknownChange()),
    ]) {
      expect(
        await _changeBetween(quality, copy, server),
        change,
        reason: '$quality: $copy here, $server on the server',
      );
    }
  });
}

void _otherFileTests() {
  test('a lossless copy whose server file has another bitrate is told as '
      'changed, neither as other tags nor as other audio', () async {
    for (final server in [640.0, 960.0]) {
      expect(
        await _changeBetween('original', ('flac', 900), ('flac', server)),
        const UnknownChange(),
        reason: '$server on the server',
      );
    }
    // The downloaded bitrate is the server's with the fraction cut off.
    expect(
      await _changeBetween('original', ('flac', 899), ('flac', 899.7)),
      const TagsOrArtworkChange(),
    );
  });
}

void _redownloadTests() {
  test('a changed download is offered again only online and while no new '
      'download of it waits or runs, and all of them while one is', () async {
    final h = await DownloadsHarness.create();
    await h.keep('t6', changed: true);
    await h.keep('t5', changed: true);
    List<(String, bool, bool)> rows() => [
      for (final row in h.state.changed)
        (row.id, row.isRedownloading, row.offersRedownload),
    ];
    await h.open();
    // A job that has ended is no new download.
    h.downloads.put([job('t6'), job('t5', status: failed)]);
    await h.container.pump();
    expect(rows(), [('t6', true, false), ('t5', false, true)]);
    expect(h.state.offersRedownloadAllChanged, isTrue);

    h.downloads.put([job('t6'), job('t5', status: const Active())]);
    await h.container.pump();
    expect(rows(), [('t6', true, false), ('t5', true, false)]);
    expect(h.state.offersRedownloadAllChanged, isFalse);

    h.downloads.put([]);
    h.isServerBlocked = true;
    await h.container.pump();
    expect(rows(), [('t6', false, false), ('t5', false, false)]);
    expect(h.state.offersRedownloadAllChanged, isFalse);
  });
}

void _damagedTests() {
  test('a damaged download is in its own list only, by title, with what is '
      'known of it', () async {
    final h = await DownloadsHarness.create();
    await h.keep('t1', damaged: true);
    await h.writeMetadata(
      't1',
      const TrackmetadataCompanion(album: Value(null)),
    );
    await h.keep('t2', damaged: true, changed: true);
    h.downloads.put([job('t1')]);
    final state = await h.open();
    expect(state.changed, isEmpty);
    expect(state.damaged, const [
      DamagedDownloadRow(
        id: 't2',
        title: 'Elm',
        artist: 'Ann',
        coverArtId: 32,
        album: 'Trees',
        isRedownloading: false,
        offersRedownload: true,
      ),
      DamagedDownloadRow(
        id: 't1',
        title: 'Fir',
        artist: 'Ann',
        coverArtId: null,
        album: null,
        isRedownloading: true,
        offersRedownload: false,
      ),
    ]);
    expect(state.offersRedownloadAllDamaged, isTrue);

    h.goOffline();
    await h.container.pump();
    expect(
      [
        for (final row in h.state.damaged)
          (row.isRedownloading, row.offersRedownload),
      ],
      [(false, false), (true, false)],
    );
    expect(h.state.offersRedownloadAllDamaged, isFalse);
  });
}

void _usageTests() {
  test('the usage is null until it is read, then counts what '
      'plays', () async {
    final h = await DownloadsHarness.create();
    expect(h.listen().usage, isNull);
    await h.open();
    expect(
      h.state.usage,
      const DownloadsUsage(trackCount: 0, bytes: 0, quality: null),
    );

    await h.keep('t2', damaged: true, bytes: 4000);
    await h.keep('t4', changed: true, quality: '192', bytes: 5000);
    await h.keep('t3', quality: '192', bytes: 700);
    final state = await h.shows((state) => state.usage?.trackCount == 2);
    expect(
      state.usage,
      const DownloadsUsage(trackCount: 2, bytes: 5700, quality: '192'),
    );
  });
}

/// Reads the fields of any state.
class _Fields extends ValueEqual {
  const _Fields(this.value);

  final Object? value;

  @override
  List<Object?> get fields => switch (value) {
    final ValueEqual state => state.fields,
    final List<Object?> list => list,
    _ => const [],
  };

  /// Each text in [value], at any depth.
  Iterable<String> get texts => [
    if (value case final String text) text,
    for (final field in fields) ..._Fields(field).texts,
  ];
}

void _pathTests() {
  test('no path of a file is anywhere in the state', () async {
    final h = await DownloadsHarness.create();
    await h.keep('t6', changed: true);
    await h.keep('t2', damaged: true);
    h.downloads.put([
      job('a', title: 'Ash'),
      job('b', status: const Active()),
      job('c', status: const Completed(sizeBytes: 5)),
      job('d', status: failed),
      job('t6'),
    ]);
    final texts = _Fields(await h.open()).texts;
    expect(texts, containsAll(['Ash', 'Alder', 'Elm']));
    expect(texts.where((text) => text.contains('/local/')), isEmpty);
  });
}
