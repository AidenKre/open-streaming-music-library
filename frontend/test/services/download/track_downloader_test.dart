import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show QueryRow, ResultSetImplementation, Selectable, Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/background/single_flight_runner.dart'
    show PassDone;
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/storage/owned_file_cleanup.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import '../../helpers/download_job.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/spy_inner_client.dart';
import '../../helpers/test_database.dart';

Future<void> _insertTrack(
  AppDatabase db,
  String uuid, {
  int revision = 1,
  String? codec,
}) async {
  await db
      .into(db.tracks)
      .insert(
        TracksCompanion.insert(
          uuidId: uuid,
          createdAt: 0,
          lastUpdated: 0,
          revision: revision,
        ),
      );
  await db
      .into(db.trackmetadata)
      .insert(
        TrackmetadataCompanion.insert(
          uuidId: uuid,
          codec: Value(codec),
          duration: const Value(120),
          bitrateKbps: const Value(320),
          sampleRateHz: const Value(44100),
          channels: const Value(2),
        ),
      );
}

Future<Track> _row(AppDatabase db, String uuid) =>
    (db.select(db.tracks)..where((t) => t.uuidId.equals(uuid))).getSingle();

/// The real database. When the sweep reads the track rows it starts a
/// rebind: a reset and a new sign-in landing while the sweep runs (the
/// statements run in the order they are issued).
class _RebindDuringSweepDb extends AppDatabase {
  _RebindDuringSweepDb() : super(NativeDatabase.memory());

  bool armed = false;

  @override
  Selectable<QueryRow> customSelect(
    String query, {
    List<Variable> variables = const [],
    Set<ResultSetImplementation<Object?, Object?>> readsFrom = const {},
  }) {
    if (armed &&
        query.startsWith('SELECT file_path, damaged_file_path FROM tracks')) {
      armed = false;
      unawaited(
        customStatement(
          "UPDATE server_binding SET local_binding_id = 'new-session'",
        ),
      );
    }
    return super.customSelect(
      query,
      variables: variables,
      readsFrom: readsFrom,
    );
  }
}

void main() {
  late AppDatabase db;
  late Directory tempDir;
  late LocalCoverArtStore coverStore;
  late SwapClient transport;
  late ApiClient api;

  setUp(() async {
    db = testDatabase(closeAtEnd: false);
    tempDir = await Directory.systemTemp.createTemp('track_downloader_test_');
    transport = SwapClient(
      MockClient((_) async => http.Response.bytes([1], 200)),
    );
    api = testApiClient('http://test:8080', transport);
    coverStore = await LocalCoverArtStore.create(
      directoryProvider: () async => tempDir,
      apiClient: api,
    );
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  TrackDownloader buildDownloader(
    http.Client client, {
    Future<void> Function(FileSystemEntity entity)? removeEntity,
    Future<IOSink> Function(File partial)? openPartial,
  }) {
    transport.inner = client;
    return TrackDownloader(
      db: db,
      coverArtStore: coverStore,
      directoryProvider: () async => tempDir,
      apiClient: api,
      removeEntity: removeEntity,
      openPartial: openPartial,
    );
  }

  test('happy path: writes file, commits to DB, returns success', () async {
    await _insertTrack(db, 'abc');
    final downloader = buildDownloader(
      MockClient((req) async {
        return http.Response.bytes(
          [1, 2, 3, 4, 5],
          200,
          headers: {'x-audio-bitrate-kbps': '320'},
        );
      }),
    );

    final progress = <double>[];
    final outcome = await downloader.download(
      job: trackJob('abc'),
      generationCheck: () => true,
      onProgress: progress.add,
      registerCanceller: (_) {},
      unregisterCanceller: () {},
    );

    expect(outcome.kind, DownloadOutcomeKind.success);
    expect(outcome.sizeBytes, 5);

    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, isNotNull);
    expect(File(row.filePath!).existsSync(), isTrue);
    expect(row.downloadedBitrateKbps, 320);
    expect(row.fileSizeBytes, 5);
  });

  Future<DownloadOutcome> run(TrackDownloader d, DownloadJob job) => d.download(
    job: job,
    generationCheck: () => true,
    onProgress: (_) {},
    registerCanceller: (_) {},
    unregisterCanceller: () {},
  );

  // A download committed while its cover is being removed (the delete of
  // another download that used it) asks for the cover only after the
  // removal, so it fetches it again instead of skipping a file about to
  // go.
  test('a cover removed while the download commits is fetched again', () async {
    await _insertTrack(db, 'abc');
    await db.customStatement(
      "UPDATE trackmetadata SET has_album_art = 1, cover_art_id = 5 "
      "WHERE uuid_id = 'abc'",
    );
    coverStore.fileFor(5).writeAsBytesSync([1]);
    var coverRequests = 0;
    final downloader = buildDownloader(
      MockClient((req) async {
        if (req.url.path.contains('cover_art')) {
          coverRequests++;
          return http.Response.bytes([6, 6], 200);
        }
        return http.Response.bytes([1, 2, 3], 200);
      }),
    );
    final asking = Completer<void>();
    final unused = Completer<bool>();
    final removal = coverStore.removeIfUnused(5, () {
      asking.complete();
      return unused.future;
    });
    await asking.future;

    final download = run(downloader, trackJob('abc'));
    await (db.select(db.tracks)..where((t) => t.uuidId.equals('abc')))
        .watchSingle()
        .firstWhere((t) => t.filePath != null);
    unused.complete(false); // asked before the commit: nothing used it

    expect(await removal, isTrue);
    expect((await download).kind, DownloadOutcomeKind.success);
    expect(coverRequests, 1);
    expect(coverStore.fileFor(5).readAsBytesSync(), [6, 6]);
  });

  // A truncated body is never committed (it would only fail at playback and
  // look damaged).
  test(
    'a body shorter than Content-Length fails and commits nothing',
    () async {
      await _insertTrack(db, 'abc');
      final downloader = buildDownloader(
        MockClient.streaming(
          (req, _) async => http.StreamedResponse(
            Stream.value([1, 2]),
            200,
            contentLength: 5,
          ),
        ),
      );
      final outcome = await downloader.download(
        job: trackJob('abc'),
        generationCheck: () => true,
        onProgress: (_) {},
        registerCanceller: (_) {},
        unregisterCanceller: () {},
      );
      expect(outcome.kind, DownloadOutcomeKind.otherFailure);
      expect(outcome.errorMessage, contains('2 of 5 bytes'));
      expect((await _row(db, 'abc')).filePath, isNull);
      expect(
        tempDir
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.contains('abc')),
        isEmpty,
        reason: 'the partial file is removed',
      );
    },
  );

  test(
    'a refusal the server says is final carries the server\'s sentence',
    () async {
      const sentence =
          "The server doesn't have permission to read this music. The "
          "server's admin needs to fix it.";
      await _insertTrack(db, 'abc');
      var calls = 0;
      final downloader = buildDownloader(
        MockClient((req) async {
          calls++;
          return http.Response(
            jsonEncode({
              'detail': {
                'error': 'track_file_unreadable',
                'message': sentence,
                'retryable': false,
              },
            }),
            503,
          );
        }),
      );
      final outcome = await run(downloader, trackJob('abc'));
      expect(outcome.kind, DownloadOutcomeKind.otherFailure);
      expect(outcome.serverSentence, sentence);
      expect(outcome.errorMessage, 'HTTP 503');
      expect(calls, 1, reason: 'the server said a retry cannot help');
      expect((await _row(db, 'abc')).filePath, isNull);
    },
  );

  test(
    'a refusal without retryable:false carries no server sentence',
    () async {
      await _insertTrack(db, 'abc');
      final downloader = buildDownloader(
        MockClient(
          (req) async => http.Response(
            jsonEncode({
              'detail': {'error': 'not_found', 'message': 'No such track.'},
            }),
            404,
          ),
        ),
      );
      final outcome = await run(downloader, trackJob('abc'));
      expect(outcome.kind, DownloadOutcomeKind.otherFailure);
      expect(outcome.serverSentence, isNull);
    },
  );

  test('a body of unknown length is accepted', () async {
    await _insertTrack(db, 'abc');
    final downloader = buildDownloader(
      MockClient.streaming(
        (req, _) async => http.StreamedResponse(Stream.value([1, 2]), 200),
      ),
    );
    final outcome = await downloader.download(
      job: trackJob('abc'),
      generationCheck: () => true,
      onProgress: (_) {},
      registerCanceller: (_) {},
      unregisterCanceller: () {},
    );
    expect(outcome.kind, DownloadOutcomeKind.success);
  });

  // A new download of a damaged track replaces the damaged file. The mark
  // names the recorded file (`markDamaged` writes it only where `file_path`
  // is that path). These jobs carry no `replacesFilePath`, as a job enqueued
  // from a row listed before the mark does: the swap's own read of the mark
  // is what supersedes the damaged file (a name other than the destination
  // is never swept otherwise).
  group('a damaged download', () {
    test(
      'a new download clears the mark and removes the damaged file',
      () async {
        await _insertTrack(db, 'abc');
        final damaged = File('${tempDir.path}/tracks/abc.bad.m4a');
        await damaged.parent.create(recursive: true);
        await damaged.writeAsBytes([9]);
        await (db.update(
          db.tracks,
        )..where((t) => t.uuidId.equals('abc'))).write(
          TracksCompanion(
            filePath: Value(damaged.path),
            damagedFilePath: Value(damaged.path),
          ),
        );
        final outcome = await run(
          buildDownloader(
            MockClient((_) async => http.Response.bytes([1, 2], 200)),
          ),
          trackJob('abc'),
        );
        expect(outcome.kind, DownloadOutcomeKind.success);
        final row = await _row(db, 'abc');
        expect(row.damagedFilePath, isNull);
        expect(File(row.filePath!).existsSync(), isTrue);
        expect(damaged.existsSync(), isFalse);
      },
    );

    test('a fence right after the commit write still removes the '
        'damaged copy', () async {
      await _insertTrack(db, 'abc');
      // A clean run counts the generation checks; the last one follows the
      // DB write.
      var checks = 0;
      await buildDownloader(
        MockClient((_) async => http.Response.bytes([1], 200)),
      ).download(
        job: trackJob('abc'),
        generationCheck: () => ++checks > 0,
        onProgress: (_) {},
        registerCanceller: (_) {},
        unregisterCanceller: () {},
      );
      final damaged = File('${tempDir.path}/tracks/abc.old.flac');
      await damaged.parent.create(recursive: true);
      await damaged.writeAsBytes([9]);
      await (db.update(db.tracks)..where((t) => t.uuidId.equals('abc'))).write(
        TracksCompanion(
          filePath: Value(damaged.path),
          damagedFilePath: Value(damaged.path),
        ),
      );
      var n = 0;
      final outcome =
          await buildDownloader(
            MockClient((_) async => http.Response.bytes([1, 2], 200)),
          ).download(
            job: trackJob('abc'),
            generationCheck: () => ++n < checks, // fenced after the write
            onProgress: (_) {},
            registerCanceller: (_) {},
            unregisterCanceller: () {},
          );
      expect(outcome.kind, DownloadOutcomeKind.cancelled);
      final row = await _row(db, 'abc');
      expect((row.filePath, row.damagedFilePath), (null, null));
      expect(damaged.existsSync(), isFalse, reason: 'no orphan left behind');
    });

    test('a damaged file at the destination path is simply replaced', () async {
      await _insertTrack(db, 'abc');
      final first = await run(
        buildDownloader(MockClient((_) async => http.Response.bytes([1], 200))),
        trackJob('abc'),
      );
      expect(first.kind, DownloadOutcomeKind.success);
      final path = (await _row(db, 'abc')).filePath!;
      await (db.update(db.tracks)..where((t) => t.uuidId.equals('abc'))).write(
        TracksCompanion(damagedFilePath: Value(path)),
      );
      await run(
        buildDownloader(
          MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
        ),
        trackJob('abc'),
      );
      final row = await _row(db, 'abc');
      expect((row.filePath, row.damagedFilePath), (path, null));
      expect(File(path).lengthSync(), 3, reason: 'the new bytes, kept');
    });
  });

  group('downloadedAtRevision', () {
    test('uses X-Track-Revision when the server sends it', () async {
      await _insertTrack(db, 'abc', revision: 7, codec: 'flac');
      // The server is ahead of the local sync (rev 9): the bytes are current
      // as of 9, so a later /changes catching the local row up to 9 must not
      // flag them.
      final downloader = buildDownloader(
        MockClient(
          (req) async => http.Response.bytes(
            [1, 2, 3],
            200,
            headers: {'x-track-revision': '9'},
          ),
        ),
      );

      await run(downloader, trackJob('abc', quality: 'original'));

      expect((await _row(db, 'abc')).downloadedAtRevision, 9);
    });

    test('without the header, falls back to the local revision read before '
        'the request', () async {
      await _insertTrack(db, 'abc', revision: 7, codec: 'flac');
      final downloader = buildDownloader(
        MockClient((req) async => http.Response.bytes([1, 2, 3], 200)),
      );

      await run(downloader, trackJob('abc', quality: 'original'));

      expect((await _row(db, 'abc')).downloadedAtRevision, 7);
    });

    test('a revision bump landing mid-download (old server, no header) leaves '
        'the download stale rather than recording it as fresh', () async {
      await _insertTrack(db, 'abc', revision: 7, codec: 'flac');
      final downloader = buildDownloader(
        MockClient((req) async => http.Response.bytes([1, 2, 3], 200)),
      );
      // A conversion lands and /changes raises the local revision after
      // the old-master bytes were already streamed.
      downloader.testHookBeforeRename = (_) async {
        await db.updateTrackRevision('abc', 8);
      };

      await run(downloader, trackJob('abc', quality: 'original'));

      final row = await _row(db, 'abc');
      expect(row.revision, 8);
      expect(row.downloadedAtRevision, 7);
      final track = TrackUI.fromQueryRow(
        (await db.getTrackByUuid('abc')).single,
      );
      expect(track.isStaleDownload, isTrue);
    });

    test('a malformed header falls back like an absent one', () async {
      await _insertTrack(db, 'abc', revision: 4, codec: 'flac');
      final downloader = buildDownloader(
        MockClient(
          (req) async => http.Response.bytes(
            [1],
            200,
            headers: {'x-track-revision': 'nope'},
          ),
        ),
      );

      await run(downloader, trackJob('abc', quality: 'original'));

      expect((await _row(db, 'abc')).downloadedAtRevision, 4);
    });
  });

  // The X-Audio-Extension header becomes part of the file name, so
  // only a plain extension is used; anything else falls back to 'audio', as
  // a missing header does, and nothing is written or deleted outside the
  // downloads folder.
  group('an unusable X-Audio-Extension header', () {
    /// Every file under the test's temp root but outside `tracks/`, with its
    /// bytes.
    Map<String, List<int>> filesOutsideDownloads() {
      final tracks = p.join(tempDir.path, 'tracks');
      return {
        for (final e in tempDir.listSync(recursive: true, followLinks: false))
          if (e is File && !p.isWithin(tracks, e.path))
            e.path: e.readAsBytesSync(),
      };
    }

    Future<String?> downloadWith(String extension) async {
      await _insertTrack(db, 'abc');
      final downloader = buildDownloader(
        MockClient(
          (req) async => http.Response.bytes(
            [1, 2, 3],
            200,
            headers: {'x-audio-extension': extension},
          ),
        ),
      );
      final outcome = await run(downloader, trackJob('abc'));
      expect(outcome.kind, DownloadOutcomeKind.success);
      return (await _row(db, 'abc')).filePath;
    }

    for (final extension in [
      'm4a/../../escape',
      r'm4a\..\..\x',
      '..',
      '',
      'a.b',
      'm4a:x',
      'm4a ',
      'abcdefghijklmnopq',
    ]) {
      test(
        '"$extension" is saved as <uuid>.audio in the downloads folder',
        () async {
          // A folder that lets a traversal resolve, and a file it would reach.
          Directory(
            p.join(tempDir.path, 'tracks', 'abc.m4a'),
          ).createSync(recursive: true);
          File(p.join(tempDir.path, 'escape')).writeAsBytesSync([9]);
          final before = filesOutsideDownloads();

          final path = await downloadWith(extension);

          expect(path, p.join(tempDir.path, 'tracks', 'abc.audio'));
          expect(File(path!).readAsBytesSync(), [1, 2, 3]);
          expect(filesOutsideDownloads(), before);
          expect(
            Directory(
              p.join(tempDir.path, 'tracks'),
            ).listSync().whereType<File>().map((f) => p.basename(f.path)),
            ['abc.audio'],
          );
        },
      );
    }

    test('a plain extension is kept', () async {
      expect(
        await downloadWith('m4a'),
        p.join(tempDir.path, 'tracks', 'abc.m4a'),
      );
    });

    // On a case-insensitive disk `abc.M4A` and `abc.m4a` are one file,
    // while the superseded set and the clean-up compare paths as strings.
    test('an upper-case extension is saved in lower case', () async {
      expect(
        await downloadWith('M4A'),
        p.join(tempDir.path, 'tracks', 'abc.m4a'),
      );
    });

    test('an upper-case extension over a damaged copy of the same name keeps '
        'the new file', () async {
      await _insertTrack(db, 'abc');
      final damaged = File(p.join(tempDir.path, 'tracks', 'abc.m4a'));
      await damaged.parent.create(recursive: true);
      await damaged.writeAsBytes([9]);
      await (db.update(db.tracks)..where((t) => t.uuidId.equals('abc'))).write(
        TracksCompanion(damagedFilePath: Value(damaged.path)),
      );

      final outcome = await run(
        buildDownloader(
          MockClient(
            (_) async => http.Response.bytes(
              [1, 2, 3],
              200,
              headers: {'x-audio-extension': 'M4A'},
            ),
          ),
        ),
        trackJob('abc'),
      );

      expect(outcome.kind, DownloadOutcomeKind.success);
      final row = await _row(db, 'abc');
      expect(
        File(row.filePath!).existsSync(),
        isTrue,
        reason: 'the new download, not cleaned up as the damaged copy',
      );
      expect(File(row.filePath!).readAsBytesSync(), [1, 2, 3]);
      expect((row.filePath, row.damagedFilePath), (damaged.path, null));
    });
  });

  group('downloadedCodec', () {
    test('uses X-Audio-Codec when the server sends it', () async {
      await _insertTrack(db, 'abc', revision: 1, codec: 'flac');
      final downloader = buildDownloader(
        MockClient(
          (req) async => http.Response.bytes(
            [1, 2, 3],
            200,
            headers: {'x-audio-codec': 'aac', 'content-type': 'audio/mp4'},
          ),
        ),
      );

      await run(downloader, trackJob('abc', quality: '192'));

      expect((await _row(db, 'abc')).downloadedCodec, 'aac');
    });

    test('a passthrough at a non-original preset keeps the source codec '
        '(mp3 requested at 320 -> mp3)', () async {
      await _insertTrack(db, 'abc', revision: 1, codec: 'mp3');
      final downloader = buildDownloader(
        MockClient(
          (req) async => http.Response.bytes(
            [1, 2, 3],
            200,
            headers: {
              'x-audio-codec': 'mp3',
              'content-type': 'audio/mpeg',
              'x-audio-bitrate-kbps': '256',
            },
          ),
        ),
      );

      await run(downloader, trackJob('abc', quality: '320'));

      expect((await _row(db, 'abc')).downloadedCodec, 'mp3');
    });

    test('fallback (no header): original quality uses the codec read at '
        'attempt time, not enqueue time', () async {
      await _insertTrack(db, 'abc', revision: 1, codec: 'mp3');
      // Converted between enqueue and the attempt: the local row already
      // carries the new master's codec when the download starts.
      await (db.update(db.trackmetadata)..where((t) => t.uuidId.equals('abc')))
          .write(const TrackmetadataCompanion(codec: Value('flac')));
      final downloader = buildDownloader(
        MockClient(
          (req) async => http.Response.bytes(
            [1, 2, 3],
            200,
            headers: {'content-type': 'audio/flac'},
          ),
        ),
      );

      await run(downloader, trackJob('abc', quality: 'original'));

      expect((await _row(db, 'abc')).downloadedCodec, 'flac');
    });

    test(
      'fallback (no header): audio/mp4 from a non-mp4 source means aac',
      () async {
        await _insertTrack(db, 'abc', revision: 1, codec: 'flac');
        final downloader = buildDownloader(
          MockClient(
            (req) async => http.Response.bytes(
              [1, 2, 3],
              200,
              headers: {'content-type': 'audio/mp4'},
            ),
          ),
        );

        await run(downloader, trackJob('abc', quality: '192'));

        expect((await _row(db, 'abc')).downloadedCodec, 'aac');
      },
    );

    test('fallback (no header): a non-mp4 content type is a passthrough of '
        'the source codec', () async {
      await _insertTrack(db, 'abc', revision: 1, codec: 'mp3');
      final downloader = buildDownloader(
        MockClient(
          (req) async => http.Response.bytes(
            [1, 2, 3],
            200,
            headers: {'content-type': 'audio/mpeg'},
          ),
        ),
      );

      await run(downloader, trackJob('abc', quality: '192'));

      expect((await _row(db, 'abc')).downloadedCodec, 'mp3');
    });

    test('a failing pre-request track-state read fails the job instead of '
        'throwing (which would leave it stuck active)', () async {
      await _insertTrack(db, 'abc');
      var requests = 0;
      final downloader = buildDownloader(
        MockClient((req) async {
          requests++;
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );
      // Break the pre-request SELECT (it joins trackmetadata).
      await db.customStatement('DROP TABLE trackmetadata');

      final outcome = await run(downloader, trackJob('abc'));

      expect(outcome.kind, DownloadOutcomeKind.otherFailure);
      expect(requests, 0, reason: 'bailed before sending the request');
    });

    test('resolveDownloadedCodec fallback table', () {
      String? resolve({
        String? header,
        String quality = '192',
        String? source,
        String? contentType,
      }) => TrackDownloader.resolveDownloadedCodec(
        headerCodec: header,
        quality: quality,
        sourceCodec: source,
        contentType: contentType,
      );

      expect(resolve(header: ' FLAC ', source: 'mp3'), 'flac');
      expect(
        resolve(header: '', source: 'mp3', contentType: 'audio/mpeg'),
        'mp3',
      );
      expect(
        resolve(quality: 'original', source: 'alac', contentType: 'audio/mp4'),
        'alac',
      );
      expect(resolve(source: 'flac', contentType: 'audio/mp4; foo=bar'), 'aac');
      expect(resolve(source: 'aac', contentType: 'audio/mp4'), 'aac');
      // An ALAC source at a preset is transcoded to AAC (lossless is never
      // under a preset bitrate), served as audio/mp4 like any AAC.
      expect(resolve(source: 'alac', contentType: 'audio/mp4'), 'aac');
      expect(resolve(source: 'flac', contentType: 'audio/flac'), 'flac');
      expect(resolve(source: 'flac'), 'flac');
    });
  });

  test(
    'generation-check turning false before headers cancels the download',
    () async {
      await _insertTrack(db, 'abc');
      final downloader = buildDownloader(
        MockClient((req) async => http.Response.bytes([1, 2, 3], 200)),
      );

      var generationValid = true;
      // Flip the gate before the very first generation check
      // (which is the pre-HTTP check).
      generationValid = false;

      final outcome = await downloader.download(
        job: trackJob('abc'),
        generationCheck: () => generationValid,
        onProgress: (_) {},
        registerCanceller: (_) {},
        unregisterCanceller: () {},
      );

      expect(outcome.kind, DownloadOutcomeKind.cancelled);
      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.filePath, isNull);
    },
  );

  test('testHookBeforeRename fires before testHookBeforeDbWrite', () async {
    await _insertTrack(db, 'abc');
    final downloader = buildDownloader(
      MockClient((req) async => http.Response.bytes([7, 7], 200)),
    );

    final calls = <String>[];
    downloader.testHookBeforeRename = (uuidId) async {
      calls.add('rename:$uuidId');
    };
    downloader.testHookBeforeDbWrite = (uuidId) async {
      calls.add('db:$uuidId');
    };

    final outcome = await downloader.download(
      job: trackJob('abc'),
      generationCheck: () => true,
      onProgress: (_) {},
      registerCanceller: (_) {},
      unregisterCanceller: () {},
    );

    expect(outcome.kind, DownloadOutcomeKind.success);
    expect(calls, ['rename:abc', 'db:abc']);
  });

  test(
    'generation flip between rename and DB write cleans up destination',
    () async {
      await _insertTrack(db, 'abc');
      final downloader = buildDownloader(
        MockClient((req) async => http.Response.bytes([7, 7], 200)),
      );

      // Allow generation to be true during HTTP + body + pre-rename, then
      // flip it false between rename and DB write.
      var generationValid = true;
      downloader.testHookBeforeDbWrite = (_) async {
        generationValid = false;
      };

      final outcome = await downloader.download(
        job: trackJob('abc'),
        generationCheck: () => generationValid,
        onProgress: (_) {},
        registerCanceller: (_) {},
        unregisterCanceller: () {},
      );

      expect(outcome.kind, DownloadOutcomeKind.cancelled);
      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.filePath, isNull);
      // The destination file should not have been left behind.
      final destFiles = Directory('${tempDir.path}/tracks').existsSync()
          ? Directory('${tempDir.path}/tracks').listSync()
          : const <FileSystemEntity>[];
      expect(
        destFiles.where(
          (f) => f.path.contains('abc') && !f.path.endsWith('.partial'),
        ),
        isEmpty,
      );
    },
  );

  test('deleted track row during commit cleans up destination', () async {
    await _insertTrack(db, 'abc');
    final downloader = buildDownloader(
      MockClient((req) async => http.Response.bytes([7, 7], 200)),
    );

    downloader.testHookBeforeDbWrite = (_) async {
      await (db.delete(
        db.trackmetadata,
      )..where((t) => t.uuidId.equals('abc'))).go();
      await (db.delete(db.tracks)..where((t) => t.uuidId.equals('abc'))).go();
    };

    final outcome = await downloader.download(
      job: trackJob('abc'),
      generationCheck: () => true,
      onProgress: (_) {},
      registerCanceller: (_) {},
      unregisterCanceller: () {},
    );

    expect(outcome.kind, DownloadOutcomeKind.cancelled);
    expect(await db.select(db.tracks).get(), isEmpty);
    final tracksDir = Directory('${tempDir.path}/tracks');
    final destFiles = tracksDir.existsSync()
        ? tracksDir.listSync().where((f) => !f.path.endsWith('.partial'))
        : const <FileSystemEntity>[];
    expect(destFiles, isEmpty);
  });

  // The downloads folder cannot be created (disk full, no permission). An
  // error escaping download() would leave the job active for good: the worker
  // pool records no outcome.
  test(
    'a downloads folder that cannot be created is an otherFailure',
    () async {
      await _insertTrack(db, 'abc');
      transport.inner = MockClient((_) async => http.Response.bytes([1], 200));
      final downloader = TrackDownloader(
        db: db,
        coverArtStore: coverStore,
        directoryProvider: () async =>
            throw const FileSystemException('Creation failed', '/no/such'),
        apiClient: api,
      );

      final outcome = await run(downloader, trackJob('abc'));

      expect(outcome.kind, DownloadOutcomeKind.otherFailure);
      expect((await _row(db, 'abc')).filePath, isNull);
    },
  );

  // A crash or a failure between writing a download and recording it leaves
  // files no track row lists. The downloader sweeps them once, before its
  // first job writes: only its own temporary names, directly in
  // <documents>/tracks, never a file a track row names, never through a link.
  group('the leftover sweep at the downloader\'s start', () {
    const u1 = '11111111-1111-4111-8111-111111111111';
    const u2 = '22222222-2222-4222-8222-222222222222';
    const u3 = '33333333-3333-4333-8333-333333333333';
    const job1 = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const job2 = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
    late Directory tracks;

    setUp(() async {
      tracks = Directory(p.join(tempDir.path, 'tracks'));
      await tracks.create();
    });

    Future<File> put(String name, {Directory? into}) async {
      final f = File(p.join((into ?? tracks).path, name));
      await f.writeAsBytes([1]);
      return f;
    }

    http.Response audio() =>
        http.Response.bytes([1, 2], 200, headers: {'x-audio-extension': 'm4a'});

    Future<void> firstDownload() async {
      await _insertTrack(db, job1);
      final outcome = await run(
        buildDownloader(MockClient((_) async => audio())),
        trackJob(job1),
      );
      expect(outcome.kind, DownloadOutcomeKind.success);
    }

    test('removes the downloader\'s own temporary files', () async {
      final leftovers = [
        await put('$u1.m4a.partial'),
        await put('$u2.new-1700000000000000.flac.partial'),
        await put('$u3.new-1700000000000000.m4a'),
      ];
      await firstDownload();
      for (final f in leftovers) {
        expect(f.existsSync(), isFalse, reason: p.basename(f.path));
      }
    });

    test(
      'keeps finished downloads and every name it does not create',
      () async {
        final kept = [
          await put('$u1.m4a'),
          await put('notes.txt'),
          await put('x$u1.m4a.partial'),
          await put('$u1.m4a.partial.keep'),
          await put('$u1.new-12.m4a.bak'),
          await put('x$u1.new-12.m4a'),
          // Wider than the names the downloader writes.
          await put('$u1.m4a.PARTIAL'),
          await put('$u1.NEW-12.m4a'),
          await put('$u1.new-.m4a'),
          await put('not-a-uuid.m4a.partial'),
        ];
        await firstDownload();
        for (final f in kept) {
          expect(f.existsSync(), isTrue, reason: p.basename(f.path));
        }
      },
    );

    test('keeps a file a track row names', () async {
      final named = await put('$u1.new-5.m4a');
      final damaged = await put('$u2.new-6.m4a');
      await _insertTrack(db, u1);
      await _insertTrack(db, u2);
      await (db.update(db.tracks)..where((t) => t.uuidId.equals(u1))).write(
        TracksCompanion(filePath: Value(named.path)),
      );
      await (db.update(db.tracks)..where((t) => t.uuidId.equals(u2))).write(
        TracksCompanion(damagedFilePath: Value(damaged.path)),
      );
      await firstDownload();
      expect(named.existsSync(), isTrue, reason: 'a row\'s file_path');
      expect(
        damaged.existsSync(),
        isTrue,
        reason: 'a row\'s damaged_file_path',
      );
    });

    test(
      'keeps a file whose name a track row gives in another folder',
      () async {
        // The app's files folder can move (a new app container); a row may
        // still give the old absolute path of this very file.
        final named = await put('$u1.new-5.m4a');
        await _insertTrack(db, u1);
        await (db.update(db.tracks)..where((t) => t.uuidId.equals(u1))).write(
          TracksCompanion(
            filePath: Value('/old/container/tracks/$u1.new-5.m4a'),
          ),
        );
        await firstDownload();
        expect(named.existsSync(), isTrue);
      },
    );

    test('looks only directly inside the downloads folder', () async {
      final outside = await put('$u1.m4a.partial', into: tempDir);
      final sub = Directory(p.join(tracks.path, 'sub'));
      await sub.create();
      final nested = await put('$u2.m4a.partial', into: sub);
      await firstDownload();
      expect(outside.existsSync(), isTrue, reason: 'outside the folder');
      expect(nested.existsSync(), isTrue, reason: 'in a subfolder');
    });

    test('leaves a link with a temporary name alone', () async {
      final elsewhere = await Directory.systemTemp.createTemp('sweep_target_');
      addTearDown(() => elsewhere.delete(recursive: true));
      final victim = File(p.join(elsewhere.path, 'victim'));
      await victim.writeAsBytes([1]);
      final link = Link(p.join(tracks.path, '$u1.m4a.partial'));
      await link.create(victim.path);
      await firstDownload();
      expect(victim.existsSync(), isTrue);
      expect(link.existsSync(), isTrue, reason: 'links are never removed');
    });

    test('sweeps nothing when the downloads folder is a link', () async {
      await tracks.delete();
      final elsewhere = await Directory.systemTemp.createTemp('sweep_target_');
      addTearDown(() => elsewhere.delete(recursive: true));
      final victim = File(p.join(elsewhere.path, '$u1.m4a.partial'));
      await victim.writeAsBytes([1]);
      await Link(tracks.path).create(elsewhere.path);
      await firstDownload();
      expect(victim.existsSync(), isTrue);
    });

    test('sweeps nothing when the track rows cannot be read', () async {
      final leftover = await put('$u1.m4a.partial');
      await db.customStatement('ALTER TABLE tracks RENAME TO tracks_moved');
      await run(
        buildDownloader(MockClient((_) async => audio())),
        trackJob(job1),
      );
      expect(leftover.existsSync(), isTrue);
    });

    // The sweep only finds; the owned-file clean-up decides each unlink. A
    // leftover of an abandoned worker that a new session's download replaced
    // under the same name between the find and the attempt is retired, not
    // deleted.
    test(
      'a leftover replaced under its name before the attempt is kept',
      () async {
        final leftover = await put('$u1.m4a.partial');
        // Hold the file's path lock, as a writer of that path would.
        final release = Completer<void>();
        final held = sharedOwnedPathLocks.withLock(
          leftover.path,
          () => release.future,
        );
        await _insertTrack(db, job1);
        late final Future<DownloadOutcome> download;
        try {
          // The sweep's row, seen through the table's own watch.
          final enqueued = db
              .select(db.ownedFileCleanupEntries)
              .watch()
              .firstWhere((rows) => rows.isNotEmpty);
          download = run(
            buildDownloader(MockClient((_) async => audio())),
            trackJob(job1),
          );
          expect(
            (await enqueued),
            isNotEmpty,
            reason: 'the sweep did not go through the owned-file clean-up',
          );
          // The new session's download writes the same name meanwhile.
          await leftover.writeAsBytes([7, 7, 7, 7]);
        } finally {
          if (!release.isCompleted) release.complete();
        }
        await held;

        expect((await download).kind, DownloadOutcomeKind.success);
        expect(
          leftover.existsSync(),
          isTrue,
          reason: 'a file whose identity changed was deleted',
        );
        expect(
          await db.select(db.ownedFileCleanupEntries).get(),
          isEmpty,
          reason: 'the row is retired, not kept for a retry',
        );
      },
    );

    // A sweep whose session ends while it runs (a reset and a new sign-in)
    // must not hand its finds to the new session's clean-up: the binding is
    // read when the sweep starts and fences it.
    test(
      'a sweep whose session changes while it runs removes nothing',
      () async {
        final rebinding = _RebindDuringSweepDb();
        addTearDown(rebinding.close);
        await seedTestBinding(rebinding);
        final leftover = await put('$u1.m4a.partial');
        rebinding.armed = true;
        transport.inner = MockClient((_) async => audio());
        final downloader = TrackDownloader(
          db: rebinding,
          coverArtStore: coverStore,
          directoryProvider: () async => tempDir,
          apiClient: api,
        );

        await run(downloader, trackJob(job1));

        expect(rebinding.armed, isFalse, reason: 'the sweep read the rows');
        expect(
          leftover.existsSync(),
          isTrue,
          reason: 'the old session\'s sweep cleaned for the new one',
        );
        expect(
          await rebinding.select(rebinding.ownedFileCleanupEntries).get(),
          isEmpty,
        );
      },
    );

    test(
      'runs once: a job\'s own temporary file survives later jobs',
      () async {
        await _insertTrack(db, job1);
        await _insertTrack(db, job2);
        // The body's listener is the downloader reading it: past the open of
        // its partial file.
        final reading = Completer<void>();
        final body = StreamController<List<int>>(onListen: reading.complete);
        final downloader = buildDownloader(
          MockClient.streaming((req, _) async {
            if (req.url.path.contains(job1)) {
              return http.StreamedResponse(
                body.stream,
                200,
                contentLength: 2,
                headers: {'x-audio-extension': 'm4a'},
              );
            }
            return http.StreamedResponse(
              Stream.value([3]),
              200,
              contentLength: 1,
              headers: {'x-audio-extension': 'm4a'},
            );
          }),
          openPartial: (partial) async {
            await partial.create();
            return partial.openWrite();
          },
        );
        final partial = File(p.join(tracks.path, '$job1.m4a.partial'));
        final first = run(downloader, trackJob(job1));
        try {
          await reading.future;
          expect(partial.existsSync(), isTrue, reason: 'first job is writing');

          final second = await run(downloader, trackJob(job2));
          expect(second.kind, DownloadOutcomeKind.success);
          expect(
            partial.existsSync(),
            isTrue,
            reason: 'a later job swept the first job\'s temporary file',
          );
        } finally {
          body.add([1]);
          body.add([2]);
          await body.close();
        }
        expect((await first).kind, DownloadOutcomeKind.success);
      },
    );
  });

  // The record step failed after the rename.
  group('a record step that throws', () {
    Future<void> failRecordWrites() => db.customStatement(
      'CREATE TRIGGER fail_record BEFORE UPDATE ON tracks '
      "BEGIN SELECT RAISE(ABORT, 'disk I/O error'); END",
    );

    test('removes the renamed file', () async {
      await _insertTrack(db, 'abc');
      final downloader = buildDownloader(
        MockClient(
          (_) async => http.Response.bytes(
            [1, 2],
            200,
            headers: {'x-audio-extension': 'm4a'},
          ),
        ),
      );
      downloader.testHookBeforeDbWrite = (_) => failRecordWrites();

      final outcome = await run(downloader, trackJob('abc'));

      expect(outcome.kind, DownloadOutcomeKind.otherFailure);
      expect((await _row(db, 'abc')).filePath, isNull);
      expect(
        Directory(p.join(tempDir.path, 'tracks')).listSync(),
        isEmpty,
        reason: 'a file no row lists is left behind',
      );
    });

    test('keeps the file when a track row names its path', () async {
      await _insertTrack(db, 'abc');
      final tracks = Directory(p.join(tempDir.path, 'tracks'));
      await tracks.create();
      // A kept damaged copy sits at the destination's name.
      final dest = File(p.join(tracks.path, 'abc.m4a'));
      await dest.writeAsBytes([9]);
      await (db.update(db.tracks)..where((t) => t.uuidId.equals('abc'))).write(
        TracksCompanion(damagedFilePath: Value(dest.path)),
      );
      final downloader = buildDownloader(
        MockClient(
          (_) async => http.Response.bytes(
            [1, 2],
            200,
            headers: {'x-audio-extension': 'm4a'},
          ),
        ),
      );
      downloader.testHookBeforeDbWrite = (_) => failRecordWrites();

      final outcome = await run(downloader, trackJob('abc'));

      expect(outcome.kind, DownloadOutcomeKind.otherFailure);
      expect(dest.existsSync(), isTrue, reason: 'a row names this path');
    });
  });

  // A reset (deleteDownloadDirectory) lands while the folder is being
  // prepared, and that stale preparation then fails. It must not drop the
  // newer preparation, or the next job would start a second sweep while the
  // second job is already writing.
  test('a stale failing preparation does not start a second sweep', () async {
    for (final u in ['j1', 'j2', 'j3']) {
      await _insertTrack(db, u);
    }
    transport.inner = MockClient(
      (_) async =>
          http.Response.bytes([1], 200, headers: {'x-audio-extension': 'm4a'}),
    );
    var calls = 0;
    final gate1 = Completer<void>();
    final gate3 = Completer<void>();
    final entered1 = Completer<void>();
    final entered3 = Completer<void>();
    final downloader = TrackDownloader(
      db: db,
      coverArtStore: coverStore,
      apiClient: api,
      directoryProvider: () async {
        final n = ++calls;
        if (n == 1) {
          entered1.complete();
          await gate1.future;
          throw const FileSystemException('Creation failed', '/gone');
        }
        if (n == 3) {
          entered3.complete();
          await gate3.future;
        }
        return tempDir;
      },
    );

    final first = run(downloader, trackJob('j1')); // preparation 1 waits
    await entered1.future;
    await downloader.deleteDownloadDirectory(); // the reset
    final second = run(downloader, trackJob('j2')); // preparation 2 waits
    await entered3.future;
    gate1.complete(); // the stale preparation fails
    expect((await first).kind, DownloadOutcomeKind.otherFailure);
    // Selects the shared preparation before its first suspension.
    final third = run(downloader, trackJob('j3')); // shares preparation 2
    gate3.complete();

    expect((await second).kind, DownloadOutcomeKind.success);
    expect((await third).kind, DownloadOutcomeKind.success);
    expect(calls, 3, reason: 'a second preparation (and sweep) started');
  });

  // The reset's delete of the downloads goes through the same checks: the
  // recorded files go through the owned-file clean-up; the downloads folder
  // goes as a whole afterwards (inside the app's own folder, links are
  // removed, never followed). A recorded file the clean-up cannot prove is
  // the app's own (outside the folder, by path or through a link) stays
  // where it is and the reset says so once.
  group('the reset\'s delete of the downloads', () {
    late Directory elsewhere;
    late Directory tracks;
    var refusing = false;

    setUp(() async {
      refusing = false;
      elsewhere = await Directory.systemTemp.createTemp('reset_elsewhere_');
      tracks = Directory(p.join(tempDir.path, 'tracks'))
        ..createSync(recursive: true);
    });
    tearDown(() async {
      if (await elsewhere.exists()) await elsewhere.delete(recursive: true);
    });

    File fileIn(Directory dir, String name, [List<int> bytes = const [1]]) =>
        File(p.join(dir.path, name))..writeAsBytesSync(bytes);

    Future<void> setPaths(String u, {String? file, String? damaged}) async {
      await _insertTrack(db, u);
      await (db.update(db.tracks)..where((t) => t.uuidId.equals(u))).write(
        TracksCompanion(
          filePath: Value(file),
          damagedFilePath: Value(damaged),
          downloadedQuality: const Value('320'),
        ),
      );
    }

    Future<List<String?>> recordedPaths() async => [
      for (final t in await db.select(db.tracks).get()) ...[
        t.filePath,
        t.damagedFilePath,
      ],
    ];

    // The removal of the downloads folder (or the link in its place) is
    // refused while [refusing] holds; otherwise it removes as the app does.
    Future<void> refusableRemove(FileSystemEntity entity) async {
      if (refusing && entity.path == tracks.path) {
        throw FileSystemException('Permission denied', entity.path);
      }
      if (entity is Directory) {
        await entity.delete(recursive: true);
      } else {
        await entity.delete();
      }
    }

    Future<Object?> reset(TrackDownloader d) async {
      try {
        await d.deleteDownloadsForReset();
        return null;
      } catch (e) {
        return e;
      }
    }

    test('every recorded file and damaged copy in the downloads folder goes, '
        'and the folder with what else it holds', () async {
      final f1 = fileIn(tracks, 'u1.m4a');
      final d2 = fileIn(tracks, 'u2.damaged.m4a');
      final f3 = fileIn(tracks, 'u3.m4a');
      final d3 = fileIn(tracks, 'u3.damaged.m4a');
      fileIn(tracks, 'u9.m4a.partial'); // not recorded
      await setPaths('u1', file: f1.path);
      await setPaths('u2', damaged: d2.path);
      await setPaths('u3', file: f3.path, damaged: d3.path);

      final error = await reset(
        buildDownloader(MockClient((_) async => http.Response('', 404))),
      );

      expect(error, isNull);
      expect(tracks.existsSync(), isFalse);
      expect(
        await recordedPaths(),
        everyElement(isNull),
        reason: 'no track refers to a download any more',
      );
    });

    test('a recorded file outside the downloads folder is left with its '
        'content and reported once', () async {
      final outside = fileIn(elsewhere, 'u1.m4a', [4, 5, 6]);
      final inside = fileIn(tracks, 'u2.m4a');
      await setPaths('u1', file: outside.path);
      await setPaths('u2', file: inside.path);
      final downloader = buildDownloader(
        MockClient((_) async => http.Response('', 404)),
      );

      final error = await reset(downloader);

      expect(error, isA<DownloadsLeftByReset>());
      expect(error.toString(), downloadsLeftByResetMessage);
      expect(outside.readAsBytesSync(), [4, 5, 6]);
      expect(inside.existsSync(), isFalse);
      expect(await recordedPaths(), everyElement(isNull));
      // The rerun (the next launch finishing the reset) has nothing to
      // report: no loop.
      expect(await reset(downloader), isNull);
      expect(outside.readAsBytesSync(), [4, 5, 6]);
    });

    test('a recorded path that is a link outside the folder is not followed: '
        'the link and its target stay, reported', () async {
      final target = fileIn(elsewhere, 'target.m4a', [7, 7]);
      final link = Link(p.join(elsewhere.path, 'u1.m4a'))
        ..createSync(target.path);
      await setPaths('u1', file: link.path);

      final error = await reset(
        buildDownloader(MockClient((_) async => http.Response('', 404))),
      );

      expect(error, isA<DownloadsLeftByReset>());
      expect(link.existsSync(), isTrue);
      expect(target.readAsBytesSync(), [7, 7]);
    });

    // A file an earlier delete queued for the clean-up (no track names
    // it any more) is part of the reset too: attempted, and reported
    // when it stays outside the folder.
    test('a file still queued by an earlier delete is attempted and, outside '
        'the folder, reported', () async {
      final outside = fileIn(elsewhere, 'old.m4a', [2, 2]);
      final inside = fileIn(tracks, 'gone.m4a');
      await db.transaction(
        () => OwnedFileCleanup(db: db, documentsDirectory: () async => tempDir)
            .enqueueInTransaction([
              outside.path,
              inside.path,
            ], localBindingId: null),
      );

      final error = await reset(
        buildDownloader(MockClient((_) async => http.Response('', 404))),
      );

      expect(error, isA<DownloadsLeftByReset>());
      expect(outside.readAsBytesSync(), [2, 2]);
      expect(inside.existsSync(), isFalse);
      expect(await db.select(db.ownedFileCleanupEntries).get(), isEmpty);
    });

    test('a link inside the folder goes as a link; its target outside is '
        'intact', () async {
      final target = fileIn(elsewhere, 'target.m4a', [8, 8, 8]);
      final link = Link(p.join(tracks.path, 'u1.m4a'))..createSync(target.path);
      await setPaths('u1', file: link.path);
      Link(p.join(tracks.path, 'stray')).createSync(target.path);

      final error = await reset(
        buildDownloader(MockClient((_) async => http.Response('', 404))),
      );

      expect(error, isNull);
      expect(link.existsSync(), isFalse);
      expect(tracks.existsSync(), isFalse);
      expect(target.readAsBytesSync(), [8, 8, 8]);
    });

    test('a recorded file reached through a linked folder inside the '
        'downloads folder is left and reported', () async {
      final real = fileIn(elsewhere, 'u1.m4a', [3, 3]);
      Link(p.join(tracks.path, 'sub')).createSync(elsewhere.path);
      await setPaths('u1', file: p.join(tracks.path, 'sub', 'u1.m4a'));

      final error = await reset(
        buildDownloader(MockClient((_) async => http.Response('', 404))),
      );

      expect(error, isA<DownloadsLeftByReset>());
      expect(real.readAsBytesSync(), [3, 3]);
      expect(tracks.existsSync(), isFalse);
    });

    test('when the reset\'s database step fails, a real downloads folder '
        'still goes with what is in it and the failure is reported', () async {
      final recorded = fileIn(tracks, 'u1.m4a');
      await setPaths('u1', file: recorded.path);
      await db.customStatement(
        'CREATE TRIGGER fail_reset BEFORE UPDATE ON tracks '
        "BEGIN SELECT RAISE(ABORT, 'disk I/O error'); END",
      );

      final error = await reset(
        buildDownloader(MockClient((_) async => http.Response('', 404))),
      );

      expect(error, isNotNull);
      expect(error, isNot(isA<DownloadsLeftByReset>()));
      expect(tracks.existsSync(), isFalse);
    });

    // Only a linked folder turns a failed database step into a report of
    // files left: with a real folder the failure itself is reported, even
    // when a recorded file outside the folder is still on the device.
    test('when the reset\'s database step fails with a real folder, a recorded '
        'file outside it stays and the failure itself is reported', () async {
      final outside = fileIn(elsewhere, 'u1.m4a', [4, 4]);
      await setPaths('u1', file: outside.path);
      await db.customStatement(
        'CREATE TRIGGER fail_reset BEFORE UPDATE ON tracks '
        "BEGIN SELECT RAISE(ABORT, 'disk I/O error'); END",
      );

      final error = await reset(
        buildDownloader(MockClient((_) async => http.Response('', 404))),
      );

      expect(error, isNotNull);
      expect(error, isNot(isA<DownloadsLeftByReset>()));
      expect(outside.readAsBytesSync(), [4, 4]);
      expect(tracks.existsSync(), isFalse);
    });

    // A directory provider that fails ends the step after the database step:
    // the download columns are cleared first.
    test('a downloads folder that cannot be found fails the reset after the '
        'download records are cleared', () async {
      final recorded = fileIn(tracks, 'u1.m4a');
      await setPaths('u1', file: recorded.path);
      final downloader = TrackDownloader(
        db: db,
        coverArtStore: coverStore,
        apiClient: api,
        directoryProvider: () async =>
            throw const FileSystemException('Not found', '/gone'),
      );

      final error = await reset(downloader);

      expect(error, isA<FileSystemException>());
      expect(await recordedPaths(), everyElement(isNull));
    });

    // A downloads folder the reset could not remove is reported,
    // so the reset reads "Reset incomplete" and keeps its marker.
    test('a downloads folder the removal leaves in place fails the reset; '
        'the next run removes it', () async {
      final locked = Directory(p.join(tracks.path, 'locked'))..createSync();
      final stuck = fileIn(locked, 'u9.m4a.partial', [5]);
      refusing = true;
      final recorded = fileIn(tracks, 'u1.m4a');
      await setPaths('u1', file: recorded.path);
      final downloader = buildDownloader(
        MockClient((_) async => http.Response('', 404)),
        removeEntity: refusableRemove,
      );

      final error = await reset(downloader);

      expect(
        error,
        isNotNull,
        reason: 'the folder and a file in it are still on the device',
      );
      expect(error, isNot(isA<DownloadsLeftByReset>()));
      expect(tracks.existsSync(), isTrue);
      expect(stuck.readAsBytesSync(), [5]);
      expect(await recordedPaths(), everyElement(isNull));

      // The next launch finishes the reset once the folder can go.
      refusing = false;
      expect(await reset(downloader), isNull);
      expect(tracks.existsSync(), isFalse);
    });

    // A folder left in place must not hide the
    // report of recorded files left outside it, whose rows this run retires.
    test('files left outside the folder are still reported when the folder '
        'stays too; the next run reports the folder', () async {
      final locked = Directory(p.join(tracks.path, 'locked'))..createSync();
      fileIn(locked, 'u9.m4a.partial', [5]);
      refusing = true; // through both runs
      final outside = fileIn(elsewhere, 'u1.m4a', [4, 5, 6]);
      await setPaths('u1', file: outside.path);
      final downloader = buildDownloader(
        MockClient((_) async => http.Response('', 404)),
        removeEntity: refusableRemove,
      );

      final first = await reset(downloader);
      expect(first, isA<DownloadsLeftByReset>());
      expect((first as DownloadsLeftByReset).count, 1);
      expect(tracks.existsSync(), isTrue);

      final second = await reset(downloader);
      expect(second, isNotNull);
      expect(second, isNot(isA<DownloadsLeftByReset>()));
      expect(outside.readAsBytesSync(), [4, 5, 6]);
    });

    // The downloads folder is a link (to a drive that is not mounted, say)
    // or a plain file. A link is removed as a link and never followed:
    // nothing behind it goes with it. A plain file is not the app's folder
    // and is left as it is. Neither stops the reset from finishing, so a
    // connect or sign-in is not refused at every launch.
    group('when the downloads folder is not a folder', () {
      FileSystemEntityType typeOf(String path) =>
          FileSystemEntity.typeSync(path, followLinks: false);
      TrackDownloader downloader() => buildDownloader(
        MockClient((_) async => http.Response('', 404)),
        removeEntity: refusableRemove,
      );

      setUp(() => tracks.deleteSync());

      // The folder could not be looked at before the database step (the
      // app's files folder was not available for a moment). Nothing behind
      // the folder is deleted until a look that succeeded says it is not a
      // link.
      TrackDownloader flakyFolder({required int failures}) {
        var calls = 0;
        return TrackDownloader(
          db: db,
          coverArtStore: coverStore,
          apiClient: api,
          directoryProvider: () async {
            if (++calls <= failures) {
              throw const FileSystemException('Not available', '/support');
            }
            return tempDir;
          },
        );
      }

      test('a linked folder whose first look fails is not cleaned through: '
          'what is behind it stays and is reported', () async {
        final drive = Directory(p.join(elsewhere.path, 'drive'))..createSync();
        Link(tracks.path).createSync(drive.path);
        final recorded = fileIn(drive, 'u1.m4a', [1, 1]);
        await setPaths('u1', file: p.join(tracks.path, 'u1.m4a'));

        final error = await reset(flakyFolder(failures: 1));

        expect(error, isA<DownloadsLeftByReset>());
        expect((error as DownloadsLeftByReset).count, 1);
        expect(recorded.readAsBytesSync(), [1, 1]);
        expect(typeOf(tracks.path), FileSystemEntityType.notFound);
        expect(await db.select(db.ownedFileCleanupEntries).get(), isEmpty);
      });

      test('a linked folder that cannot be looked at at all: nothing behind '
          'it is deleted, the link stays and the step fails', () async {
        final drive = Directory(p.join(elsewhere.path, 'drive'))..createSync();
        Link(tracks.path).createSync(drive.path);
        final recorded = fileIn(drive, 'u1.m4a', [1, 1]);
        await setPaths('u1', file: p.join(tracks.path, 'u1.m4a'));

        final error = await reset(flakyFolder(failures: 1000));

        expect(error, isA<FileSystemException>());
        expect(error, isNot(isA<DownloadsLeftByReset>()));
        expect(recorded.readAsBytesSync(), [1, 1]);
        expect(typeOf(tracks.path), FileSystemEntityType.link);
        // The database step ran as for a real folder: the record is cleared
        // and a clean-up row is queued for the path through the link.
        expect(await recordedPaths(), everyElement(isNull));
        expect(
          [
            for (final r in await db.select(db.ownedFileCleanupEntries).get())
              r.path,
          ],
          [p.join(tracks.path, 'u1.m4a')],
        );

        // Until the reset finishes no binding exists (a pending reset runs
        // before anything binds), and a clean-up pass without one attempts
        // nothing: the queued row does not reach the file behind the link.
        final pass = await OwnedFileCleanup(
          db: db,
          documentsDirectory: () async => tempDir,
          locks: OwnedPathLocks(),
        ).runPass(const {'coldStart'});
        expect(pass, isA<PassDone>());
        expect(recorded.readAsBytesSync(), [1, 1]);
        expect(await db.select(db.ownedFileCleanupEntries).get(), hasLength(1));

        // The next run, whose look works, finds the link: the queued row is
        // dropped, the file behind the link stays and is reported, the link
        // goes.
        final next = await reset(flakyFolder(failures: 0));

        expect(next, isA<DownloadsLeftByReset>());
        expect((next as DownloadsLeftByReset).count, 1);
        expect(recorded.readAsBytesSync(), [1, 1]);
        expect(typeOf(tracks.path), FileSystemEntityType.notFound);
        expect(await db.select(db.ownedFileCleanupEntries).get(), isEmpty);
      });

      test(
        'a dangling link is removed as a link and the reset completes',
        () async {
          Link(tracks.path).createSync(p.join(elsewhere.path, 'unmounted'));

          final error = await reset(downloader());

          expect(error, isNull);
          expect(typeOf(tracks.path), FileSystemEntityType.notFound);
          expect(
            typeOf(p.join(elsewhere.path, 'unmounted')),
            FileSystemEntityType.notFound,
          );
        },
      );

      // A reset deletes nothing behind a link: not even a file a track row
      // records through the linked folder. It stays and is reported once.
      test(
        'a link to a folder outside the app\'s folder goes as a link; '
        'what is behind it stays, recorded downloads reported once',
        () async {
          final drive = Directory(p.join(elsewhere.path, 'drive'))
            ..createSync();
          final kept = fileIn(drive, 'not-recorded.m4a', [9, 9]);
          final nested = Directory(p.join(drive.path, 'sub'))..createSync();
          final keptNested = fileIn(nested, 'u7.m4a', [7]);
          Link(tracks.path).createSync(drive.path);
          final recorded = fileIn(drive, 'u1.m4a', [1, 1]);
          await setPaths('u1', file: p.join(tracks.path, 'u1.m4a'));
          final d = downloader();

          final error = await reset(d);

          expect(error, isA<DownloadsLeftByReset>());
          expect((error as DownloadsLeftByReset).count, 1);
          expect(typeOf(tracks.path), FileSystemEntityType.notFound);
          expect(kept.readAsBytesSync(), [9, 9]);
          expect(keptNested.readAsBytesSync(), [7]);
          expect(recorded.readAsBytesSync(), [1, 1]);
          expect(await recordedPaths(), everyElement(isNull));
          expect(await db.select(db.ownedFileCleanupEntries).get(), isEmpty);
          // The next launch finishing the reset has nothing to report.
          expect(await reset(d), isNull);
          expect(recorded.readAsBytesSync(), [1, 1]);
        },
      );

      test('a recorded download behind a link to a folder inside the app\'s '
          'folder stays and is reported', () async {
        final other = Directory(p.join(tempDir.path, 'other'))..createSync();
        final recorded = fileIn(other, 'u1.m4a', [2, 2]);
        final damaged = fileIn(other, 'u1.damaged.m4a', [3]);
        Link(tracks.path).createSync(other.path);
        await setPaths(
          'u1',
          file: p.join(tracks.path, 'u1.m4a'),
          damaged: p.join(tracks.path, 'u1.damaged.m4a'),
        );

        final error = await reset(downloader());

        expect(error, isA<DownloadsLeftByReset>());
        expect((error as DownloadsLeftByReset).count, 2);
        expect(typeOf(tracks.path), FileSystemEntityType.notFound);
        expect(recorded.readAsBytesSync(), [2, 2]);
        expect(damaged.readAsBytesSync(), [3]);
      });

      test('a file an earlier delete queued behind the linked folder stays '
          'and is reported once', () async {
        final drive = Directory(p.join(elsewhere.path, 'drive'))..createSync();
        Link(tracks.path).createSync(drive.path);
        final queued = fileIn(drive, 'old.m4a', [5, 5]);
        await db.transaction(
          () =>
              OwnedFileCleanup(
                db: db,
                documentsDirectory: () async => tempDir,
              ).enqueueInTransaction([
                p.join(tracks.path, 'old.m4a'),
              ], localBindingId: null),
        );
        final d = downloader();

        final error = await reset(d);

        expect(error, isA<DownloadsLeftByReset>());
        expect(queued.readAsBytesSync(), [5, 5]);
        expect(await db.select(db.ownedFileCleanupEntries).get(), isEmpty);
        expect(await reset(d), isNull);
        expect(queued.readAsBytesSync(), [5, 5]);
      });

      // The reset's database step fails (the rows stay as they were).
      group('when the reset\'s database step fails', () {
        Future<void> failTrackWrites() => db.customStatement(
          'CREATE TRIGGER fail_reset BEFORE UPDATE ON tracks '
          "BEGIN SELECT RAISE(ABORT, 'disk I/O error'); END",
        );

        test(
          'what is behind the link stays and is reported; the link goes',
          () async {
            final drive = Directory(p.join(elsewhere.path, 'drive'))
              ..createSync();
            Link(tracks.path).createSync(drive.path);
            final recorded = fileIn(drive, 'u1.m4a', [1, 1]);
            await setPaths('u1', file: p.join(tracks.path, 'u1.m4a'));
            await failTrackWrites();

            final error = await reset(downloader());

            expect(error, isA<DownloadsLeftByReset>());
            expect((error as DownloadsLeftByReset).count, 1);
            expect(recorded.readAsBytesSync(), [1, 1]);
            expect(typeOf(tracks.path), FileSystemEntityType.notFound);
          },
        );

        test('nothing recorded behind the link: the failure itself is '
            'reported; the link goes', () async {
          final drive = Directory(p.join(elsewhere.path, 'drive'))
            ..createSync();
          final kept = fileIn(drive, 'not-recorded.m4a', [9]);
          Link(tracks.path).createSync(drive.path);
          await setPaths('u1', file: p.join(elsewhere.path, 'gone.m4a'));
          await failTrackWrites();

          final error = await reset(downloader());

          expect(error, isNot(isA<DownloadsLeftByReset>()));
          expect(error, isNotNull);
          expect(kept.readAsBytesSync(), [9]);
          expect(typeOf(tracks.path), FileSystemEntityType.notFound);
        });

        test('when the recorded downloads cannot be read either, the link '
            'stays, so the next run finds and reports them', () async {
          final drive = Directory(p.join(elsewhere.path, 'drive'))
            ..createSync();
          Link(tracks.path).createSync(drive.path);
          final recorded = fileIn(drive, 'u1.m4a', [1, 1]);
          await setPaths('u1', file: p.join(tracks.path, 'u1.m4a'));
          final table =
              (await db
                      .customSelect(
                        "SELECT sql FROM sqlite_master "
                        "WHERE name = 'owned_file_cleanup'",
                      )
                      .getSingle())
                  .read<String>('sql');
          await db.customStatement('DROP TABLE owned_file_cleanup');
          final d = downloader();

          final error = await reset(d);

          expect(error, isNotNull);
          expect(error, isNot(isA<DownloadsLeftByReset>()));
          expect(typeOf(tracks.path), FileSystemEntityType.link);
          expect(recorded.readAsBytesSync(), [1, 1]);

          // The next launch, with the database readable again.
          await db.customStatement(table);
          final next = await reset(d);
          expect(next, isA<DownloadsLeftByReset>());
          expect(recorded.readAsBytesSync(), [1, 1]);
          expect(typeOf(tracks.path), FileSystemEntityType.notFound);
        });
      });

      test('a link to a folder inside the app\'s folder goes as a link; '
          'that folder stays', () async {
        final other = Directory(p.join(tempDir.path, 'other'))..createSync();
        final kept = fileIn(other, 'u9.m4a', [6]);
        Link(tracks.path).createSync(other.path);

        final error = await reset(downloader());

        expect(error, isNull);
        expect(typeOf(tracks.path), FileSystemEntityType.notFound);
        expect(kept.readAsBytesSync(), [6]);
      });

      test('a plain file is left as it is and the reset completes', () async {
        final file = File(tracks.path)..writeAsBytesSync([3, 1, 4]);

        final error = await reset(downloader());

        expect(error, isNull);
        expect(typeOf(tracks.path), FileSystemEntityType.file);
        expect(file.readAsBytesSync(), [3, 1, 4]);
      });

      test('a link the removal leaves in place fails the reset; the next run '
          'removes it', () async {
        Link(tracks.path).createSync(p.join(elsewhere.path, 'unmounted'));
        refusing = true;
        final d = downloader();

        final error = await reset(d);

        expect(error, isA<FileSystemException>());
        expect(typeOf(tracks.path), FileSystemEntityType.link);

        refusing = false;
        expect(await reset(d), isNull);
        expect(typeOf(tracks.path), FileSystemEntityType.notFound);
      });
    });
  });

  test('non-2xx HTTP becomes otherFailure', () async {
    final downloader = buildDownloader(
      MockClient((req) async => http.Response('not found', 404)),
    );

    final outcome = await downloader.download(
      job: trackJob('abc'),
      generationCheck: () => true,
      onProgress: (_) {},
      registerCanceller: (_) {},
      unregisterCanceller: () {},
    );
    expect(outcome.kind, DownloadOutcomeKind.otherFailure);
    expect(outcome.errorMessage, contains('404'));
  });

  // The stream URI is built from the downloader's own (scope-bound) client's
  // base URL, never a process-wide one.
  test('requests the stream from its own client\'s base URL', () async {
    await _insertTrack(db, 'abc');
    final seen = <Uri>[];
    final downloader = TrackDownloader(
      db: db,
      coverArtStore: coverStore,
      directoryProvider: () async => tempDir,
      apiClient: testApiClient(
        'http://scope:9/base',
        MockClient((req) async {
          seen.add(req.url);
          return http.Response.bytes([1, 2, 3], 200);
        }),
      ),
    );

    final outcome = await run(downloader, trackJob('abc', quality: '256'));

    expect(outcome.kind, DownloadOutcomeKind.success);
    expect(seen.map((u) => u.toString()), [
      'http://scope:9/base/tracks/abc/stream?quality=256',
    ]);
  });

  // Downloads authenticate with the header that the scope's
  // AuthenticatedClient adds; the media token never appears in the download
  // URI (only JustAudioEngine puts a token in a URL).
  test('downloads carry the bearer header and no token in the URL', () async {
    await _insertTrack(db, 'abc');
    final seen = <http.BaseRequest>[];
    final downloader = TrackDownloader(
      db: db,
      coverArtStore: coverStore,
      directoryProvider: () async => tempDir,
      apiClient: testApiClient(
        'http://scope:9',
        AuthenticatedClient(
          MockClient((req) async {
            seen.add(req);
            return http.Response.bytes([1, 2, 3], 200);
          }),
          const Credentials(
            token: 'api-token-A',
            mediaToken: 'media-token-A',
            userId: 7,
            username: 'alice',
          ),
          permit: const FixedPermit(),
        ),
      ),
    );

    final outcome = await run(downloader, trackJob('abc', quality: '256'));

    expect(outcome.kind, DownloadOutcomeKind.success);
    expect(seen.single.headers['Authorization'], 'Bearer api-token-A');
    expect(
      seen.single.url.toString(),
      'http://scope:9/tracks/abc/stream?quality=256',
    );
  });
}
